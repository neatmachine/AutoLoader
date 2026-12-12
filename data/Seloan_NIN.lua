local autoloader = require("autoloader")
local common_job = require("common_job")
local codex = require("autoloader-codex")
local log = require("autoloader-logger")
local utils = require("autoloader-utils")
local autosets = require("autoloader-sets")
autoloader.auto_movement = "on"

function before_get_sets()
    
    -- R1+Up = ^F7
    if player and player.sub_job and player.sub_job:lower() == "war" then
        autoloader.register_keybind("^F7", "input /ja Provoke <stnpc>")
    end

    -- R1+Down = ^F8
    autoloader.register_keybind("^F8", "input //gs c utsusemi")

    -- R1+Left = ^F9
    -- R1+Right = ^F10

    -- R1+L1+Up = !F7
    -- R1+L1+Down = !F8
    -- R1+L1+Left = !F9
    -- R1+L1+Right = !F10
end

function before_precast(spell)
    local terminate = common_job.auto_remedy(spell)
    if terminate == true then return true end

    terminate = common_job.auto_echo_drops(spell)
    if terminate == true then return true end
end

function before_self_command(cmd)
    local a1 = cmd:match("^(%S+)")
    a1 = (a1 or ""):lower()

    if a1 == "utsu" or a1 == "utsusemi" then
        common_job.auto_utsusemi()
        return true
    end
end