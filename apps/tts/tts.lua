-- tts.lua - text to speech over a Simple Radio signal
--
--   local tts = require("tts")
--   tts.say("the reactor is at full output")
--
-- Two backends:
--   "dectalk"  DECtalk, the classic Moonbase Alpha / Hawking voice.
--              Returns 11 kHz WAV, resampled here to 48 kHz.
--              Supports inline DECtalk codes: [:nb], [:rate 120], phonemes.
--   "ccspeaks" SquidDev's service. Returns DFPWM directly, so it is
--              cheaper to decode, but sounds like a plain modern voice.

local dfpwm = require("cc.audio.dfpwm")

local M = {}

M.backend = "dectalk"
M.volume = 1.0
M.voice = nil        -- dectalk: "nh" Paul, "nb" Betty, "nf" Frank,
                     -- "nk" Kit, "nr" Rita, "nu" Ursula, "nw" Wendy,
                     -- "nd" Dennis, "nh" is the default
M.normalize = true   -- dectalk output is quiet; lift it toward full scale
M.maxChars = 300     -- server limit is 1024, but shorter keeps memory down
M.hardLimit = 1024   -- the server's own cap on one request

local ENDPOINTS = {
    dectalk = "https://tts.cyzon.us/tts",
    ccspeaks = "https://music.madefor.cc/tts"
}

local RATE = 48000
local PACKET = 960        -- samples per radio packet
local BLOCK = 24000       -- samples per route() call: 0.5s, 25 packets
local MAXSAMPLES = 131072 -- hard limit enforced by the insulator
local PEAK = 28000        -- normalisation target, leaves headroom

local socket

local function getSocket()
    local ok, name = pcall(peripheral.getName, socket)

    if not socket or not ok or not peripheral.isPresent(name) then
        socket = peripheral.find("simpleradio:insulator")
    end

    return assert(socket, "no Simple Radio insulator attached")
end

-- CC aborts a coroutine that runs too long without yielding, and
-- resampling a long clip easily gets there.
local function yield()
    os.queueEvent("tts_yield")
    os.pullEvent("tts_yield")
end

-- Split on sentence boundaries, falling back to word boundaries, so no
-- single request exceeds the service's length limit.
local function split(text, limit)
    local parts, buf = {}, ""

    local function flush()
        buf = buf:match("^%s*(.-)%s*$")

        if buf ~= "" then
            parts[#parts + 1] = buf
        end

        buf = ""
    end

    for piece in text:gmatch("[^%.%?!]+[%.%?!]*%s*") do
        if #piece > limit then
            flush()

            for word in piece:gmatch("%S+") do
                if #buf + #word + 1 > limit then
                    flush()
                end

                while #word > limit do
                    parts[#parts + 1] = word:sub(1, limit)
                    word = word:sub(limit + 1)
                end

                buf = buf == "" and word or (buf .. " " .. word)
            end

            flush()
        elseif #buf + #piece > limit then
            flush()
            buf = piece
        else
            buf = buf .. piece
        end
    end

    flush()

    return parts
end

-- Tone and phoneme sequences are timing-sensitive: splitting them puts a
-- buffering gap in the middle of the tune. They are also far denser than
-- speech (the 640-character Mario theme is only 11 seconds), so the whole
-- thing fits one request comfortably.
local function musical(text)
    return text:find("%[:t%s*%d", 1) ~= nil
        or text:find("%[:phoneme", 1) ~= nil
        or text:find("%[:tone", 1) ~= nil
end

local function fetch(text)
    local url = ENDPOINTS[M.backend]

    assert(url, "unknown backend: " .. tostring(M.backend))

    if M.voice and M.backend == "dectalk" then
        text = "[:" .. M.voice .. "]" .. text
    end

    url = url .. "?text=" .. textutils.urlEncode(text)

    if M.voice and M.backend == "ccspeaks" then
        url = url .. "&voice=" .. textutils.urlEncode(M.voice)
    end

    local h, err = http.get(url, nil, true)

    if not h then
        return nil, err or "request failed"
    end

    local code = h.getResponseCode and h.getResponseCode() or 200
    local data = h.readAll()

    h.close()

    if code ~= 200 then
        return nil, "server returned " .. tostring(code)
    end

    if not data or #data == 0 then
        return nil, "empty response"
    end

    return data
end

-- route() returns false while the radio buffer is full. Wait for it to
-- drain rather than guessing at timings; the timer is a safety net, since
-- an unpowered socket never drains and would otherwise hang forever.
local function send(samples, volume)
    local sock = getSocket()

    while not sock.route(samples, volume) do
        local timer = os.startTimer(2)

        while true do
            local ev, id = os.pullEvent()

            if ev == "socket_buffer_empty" then
                os.cancelTimer(timer)
                break
            elseif ev == "timer" and id == timer then
                break
            end
        end
    end
end

local function pad(samples)
    while #samples % PACKET ~= 0 do
        samples[#samples + 1] = 0
    end

    return samples
end

------------------------------------------------------------------ dfpwm

local function playDfpwm(data, volume)
    local decoder = dfpwm.make_decoder()
    local off = 1
    local step = BLOCK / 8 -- dfpwm packs 8 samples per byte

    while off <= #data do
        local samples = decoder(data:sub(off, off + step - 1))

        off = off + step

        for i = 1, #samples do
            samples[i] = samples[i] * 256
        end

        pad(samples)

        if #samples > 0 and #samples <= MAXSAMPLES then
            send(samples, volume)
        end
    end
end

-------------------------------------------------------------------- wav

local function u16(s, i)
    local a, b = s:byte(i, i + 1)

    return a + b * 256
end

local function u32(s, i)
    local a, b, c, d = s:byte(i, i + 3)

    return a + b * 256 + c * 65536 + d * 16777216
end

-- Walk the chunk list rather than assuming a 44-byte header.
local function parseWav(data)
    if #data < 44 or data:sub(1, 4) ~= "RIFF" or data:sub(9, 12) ~= "WAVE" then
        return nil, "not a WAV file"
    end

    local off = 13
    local rate, bits, channels

    while off + 8 <= #data do
        local id = data:sub(off, off + 3)
        local size = u32(data, off + 4)
        local body = off + 8

        if id == "fmt " then
            channels = u16(data, body + 2)
            rate = u32(data, body + 4)
            bits = u16(data, body + 14)
        elseif id == "data" then
            if not rate then
                return nil, "malformed WAV: data before fmt"
            end

            if bits ~= 16 then
                return nil, bits .. "-bit audio unsupported"
            end

            return {
                rate = rate,
                channels = channels,
                start = body,
                count = math.floor(math.min(size, #data - body + 1) / 2 / channels)
            }
        end

        off = body + size + (size % 2)
    end

    return nil, "no data chunk"
end

local function decodeWav(data, info)
    local out = {}
    local pos = info.start
    local ch = info.channels
    local peak = 1

    for i = 1, info.count do
        local acc = 0

        for _ = 1, ch do
            local lo, hi = data:byte(pos, pos + 1)
            local v = lo + hi * 256

            if v >= 32768 then
                v = v - 65536
            end

            acc = acc + v
            pos = pos + 2
        end

        local s = ch > 1 and (acc / ch) or acc

        out[i] = s

        if s < 0 then
            s = -s
        end

        if s > peak then
            peak = s
        end

        if i % 20000 == 0 then
            yield()
        end
    end

    return out, peak
end

-- Linear resample straight into radio-sized blocks, so the whole
-- 48 kHz signal never exists in memory at once.
local function playWav(data, volume)
    local info, err = parseWav(data)

    if not info then
        return false, err
    end

    local src, peak = decodeWav(data, info)
    local gain = (M.normalize and peak > 0) and (PEAK / peak) or 1

    local step = info.rate / RATE
    local n = #src
    local total = math.floor((n - 1) / step) + 1
    local j = 0

    while j < total do
        local block = {}
        local last = math.min(j + BLOCK, total)

        for k = j, last - 1 do
            local p = k * step
            local i0 = math.floor(p)
            local a = src[i0 + 1]
            local b = src[i0 + 2] or a

            block[k - j + 1] = (a + (b - a) * (p - i0)) * gain
        end

        j = last

        pad(block)
        send(block, volume)
        yield()
    end

    return true
end

------------------------------------------------------------------ public

local function playData(data, volume)
    if data:sub(1, 4) == "RIFF" then
        return playWav(data, volume)
    end

    playDfpwm(data, volume)

    return true
end

--- Speak text over the radio. Returns true, or false plus an error message.
function M.say(text, volume)
    text = tostring(text or ""):match("^%s*(.-)%s*$")

    if text == "" then
        return false, "nothing to say"
    end

    volume = volume or M.volume

    -- Collapse newlines so a tune kept in a file arrives as one line.
    text = text:gsub("%s+", " ")

    local parts

    if musical(text) then
        if #text > M.hardLimit then
            return false, ("tone sequence is %d characters, the server allows %d")
                :format(#text, M.hardLimit)
        end

        parts = {text}
    else
        parts = split(text, math.min(M.maxChars, M.hardLimit))
    end

    for _, part in ipairs(parts) do
        local data, err = fetch(part)

        if not data then
            return false, err
        end

        local ok, perr = playData(data, volume)

        if not ok then
            return false, perr
        end
    end

    return true
end

--- Render without playing, so a phrase can be cached and replayed later.
function M.render(text)
    return fetch(tostring(text or ""):match("^%s*(.-)%s*$"))
end

--- Play data previously returned by render().
function M.play(data, volume)
    return playData(data, volume or M.volume)
end

return M
