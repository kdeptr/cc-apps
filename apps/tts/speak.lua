-- speak.lua - say something over the radio
--
--   speak the reactor is at full output
--   speak -v nb warning, pressure is high     use Betty's voice
--   speak -b ccspeaks a modern sounding voice
--   speak -f tune.txt                         read the text from a file
--   speak                                     interactive, Ctrl+T to quit
--
-- Use -f for anything long or multi-line. CC's terminal paste stops at
-- the first newline, so pasting a multi-line tune only plays line one.
--
-- DECtalk voices: nh Paul (default), nb Betty, nf Frank, nd Dennis,
--                 nk Kit, nr Rita, nu Ursula, nw Wendy
--
-- DECtalk codes work inline too:
--   speak [:rate 90] slow and ominous
--   speak [:phoneme on] [hxeh<300,10>low]

local tts = require("tts")

local args = {...}
local words = {}
local file = nil
local i = 1

while i <= #args do
    local a = args[i]

    if a == "-v" and args[i + 1] then
        tts.voice = args[i + 1]
        i = i + 2
    elseif a == "-b" and args[i + 1] then
        tts.backend = args[i + 1]
        i = i + 2
    elseif a == "-f" and args[i + 1] then
        file = args[i + 1]
        i = i + 2
    else
        words[#words + 1] = a
        i = i + 1
    end
end

local function say(text)
    local ok, err = tts.say(text)

    if not ok then
        printError(err)
    end
end

if file then
    local path = shell.resolve(file)

    if not fs.exists(path) then
        printError("no such file: " .. path)
        return
    end

    local h = fs.open(path, "r")
    local text = h.readAll()

    h.close()
    say(text)

    return
end

if #words > 0 then
    say(table.concat(words, " "))
    return
end

print("Simple Radio TTS (" .. tts.backend .. "). Type a line to speak it, Ctrl+T to quit.")

while true do
    write("> ")

    local line = read()

    if line and line:match("%S") then
        say(line)
    end
end
