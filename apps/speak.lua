-- speak.lua - say something over the radio
--
--   speak the reactor is at full output
--   speak -v nb warning, pressure is high     use Betty's voice
--   speak -b ccspeaks a modern sounding voice
--   speak                                     interactive, Ctrl+T to quit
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
local i = 1

while i <= #args do
    local a = args[i]

    if a == "-v" and args[i + 1] then
        tts.voice = args[i + 1]
        i = i + 2
    elseif a == "-b" and args[i + 1] then
        tts.backend = args[i + 1]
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
