package.path = "./libs/?.lua;" .. package.path

package.preload["Modes"] = function()
    function M(values)
        values.current = values[1]
        function values:set(value) self.current = value end
        function values:cycle()
            for i, value in ipairs(self) do
                if self.current == value then
                    self.current = self[i % #self + 1]
                    return
                end
            end
        end
        return values
    end
    return M
end

package.preload["lists"] = function()
    function L(values)
        function values:append(value) self[#self + 1] = value end
        function values:reverse()
            local reversed = L {}
            for i = #self, 1, -1 do reversed:append(self[i]) end
            return reversed
        end
        return values
    end
    return L
end

empty = {}
local augmented_hands = { name = "TH Hands", augments = { "Treasure Hunter +1" } }
local saved_sets = {
    idle = {
        head = "Idle Head", body = "Idle Body", hands = "Idle Hands",
        feet = "Idle Feet", back = "Idle Back", neck = "Idle Neck",
        waist = "Idle Waist", ammo = "Idle Ammo", range = "Idle Bow",
        left_ear = "Idle Earring",
        left_ring = "Idle Ring", right_ring = "Swap Ring",
    },
    th = {
        head = "TH Head", hands = augmented_hands,
        body = empty, feet = "", back = "empty",
        neck = { name = "empty" }, waist = false,
    },
    dt = { head = "DT Head", body = "DT Body" },
    learning = { head = "Learning Head", hands = "Learning Hands", body = empty },
    fastcast = { head = "Cast Head", body = "Cast Body", hands = "Cast Hands" },
    elemental = { head = "Magic Head", body = "Magic Body", hands = "Magic Hands" },
    ring = { left_ring = "Swap Ring" },
    ranged_weapon = { range = "Lock Gun" },
    aliased_weapon = { ranged = "Alias Bow", ear1 = "Alias Earring" },
    cape = { back = "User Cape" },
    exp = { back = "User EXP Cape" },
    warriors_charge = { feet = "Ability Feet" },
    blank = { head = "", body = empty, hands = { name = "" }, feet = "EMPTY" },
}

package.preload["autoloader-sets"] = function()
    return {
        help_topic = { title = "sets" },
        get = function(name) return saved_sets[name] end,
        build_set = function(names)
            local combined = {}
            for _, name in ipairs(names) do
                for slot, item in pairs(saved_sets[name] or {}) do
                    combined[slot] = item
                end
            end
            return combined
        end,
    }
end

package.preload["autoloader-codex"] = function()
    return {
        CORE_SETS = { melee = {}, idle = {} },
        INSTANT_SPELLS = {},
        SPELL_CASTING_SETS = {},
        get_base = function(name) return name end,
    }
end

package.preload["resources"] = function()
    return {}
end

package.preload["common_job"] = function()
    return {
        init_element = function() end,
        auto_remedy = function() return false end,
        auto_echo_drops = function() return false end,
    }
end

local disabled, pending, blocked, equipment, messages = {}, {}, {}, {}, {}
local now, target, prerender = 0, nil, nil
socket = { gettime = function() return now end }
local slot_aliases = { ranged = "range", ear1 = "left_ear" }
for _, slot in ipairs({
    "main", "sub", "range", "ammo", "head", "body", "hands", "legs",
    "feet", "back", "left_ring", "right_ring", "left_ear", "right_ear", "neck", "waist",
}) do slot_aliases[slot] = slot end

function set_combine(...)
    local combined = {}
    for _, set in ipairs({ ... }) do
        for slot, item in pairs(set) do
            local normalized = slot_aliases[slot]
            if normalized then combined[normalized] = item end
        end
    end
    return combined
end

player = { status = "Idle", equipment = equipment }
for slot, item in pairs(saved_sets.idle) do equipment[slot] = item end
equipment.ammo = "Manual Ammo"
disabled.ammo = true

-- Mirrors GearSwap: equip() holds back items for slots already disabled, and
-- the user-environment enable() equips whatever was held back for that slot.
function enable(slot)
    slot = assert(slot_aliases[slot])
    disabled[slot] = nil
    if blocked[slot] then
        pending[slot], blocked[slot] = blocked[slot], nil
    end
end
function disable(slot) disabled[assert(slot_aliases[slot])] = true end
function equip(set)
    for slot, item in pairs(set_combine(set)) do
        if disabled[slot] then blocked[slot] = item else pending[slot] = item end
    end
end

windower = {
    ffxi = {
        get_mob_by_target = function() return target end,
    },
    register_event = function(event, handler)
        assert(event == "prerender" and not prerender)
        prerender = handler
        return 1
    end,
    unregister_event = function(id)
        assert(id == 1)
        prerender = nil
    end,
    add_to_chat = function(_, message)
        messages[#messages + 1] = message:gsub("\31.", "")
    end,
    send_command = function(command)
        local message = command:match("^input /echo (.*)$")
        assert(message, "Unexpected command: " .. command)
        messages[#messages + 1] = message
    end,
}

local autoloader = require("autoloader")
local log = require("autoloader-logger")

local function flush()
    for slot, item in pairs(pending) do equipment[slot] = item end
    pending = {}
end

local function command(text)
    messages = {}
    pending = {} -- GearSwap clears its equip list when an event starts
    self_command(text)
    flush()
end

local function poll_exp(monster)
    target = monster
    now = now + 3
    messages, pending = {}, {}
    assert(prerender, "EXP polling should be registered")
    prerender()
    flush()
end

local function load_job(job)
    file_unload()
    for _, hook in ipairs({
        "before_get_sets", "before_precast", "after_precast", "after_midcast",
        "after_aftercast", "after_status_change", "before_self_command",
    }) do
        _G[hook] = assert(autoloader["stub_" .. hook])
    end
    dofile("data/Seloan_" .. job .. ".lua")
end

local function expect_message(message)
    assert(#messages == 1, "Expected exactly one message, got " .. #messages)
    assert(messages[1] == message, messages[1])
end

local function expect_th_lock()
    assert(equipment.head == "TH Head" and disabled.head)
    assert(equipment.hands == augmented_hands and disabled.hands)
end

command("a lock th")
expect_message("Lock: th")
expect_th_lock()
for _, slot in ipairs({ "body", "feet", "back", "neck", "waist", "left_ring", "right_ring" }) do
    assert(not disabled[slot], slot .. " should remain unlocked")
    assert(equipment[slot] == saved_sets.idle[slot], slot .. " should not be emptied")
end
assert(disabled.ammo and equipment.ammo == "Manual Ammo")
assert(saved_sets.th.body == empty and saved_sets.th.back == "empty")

local spell = { english = "Stone", action_type = "Magic", skill = "Elemental Magic" }
precast(spell)
flush()
expect_th_lock()
assert(equipment.body == "Cast Body" and not disabled.body)
midcast(spell)
flush()
expect_th_lock()
assert(equipment.body == "Magic Body")
aftercast(spell)
flush()
expect_th_lock()
assert(equipment.body == "Idle Body")

command("a lock dt")
expect_message("Lock: dt")
assert(equipment.head == "DT Head" and disabled.head)
assert(equipment.body == "DT Body" and disabled.body)
assert(equipment.hands == "Idle Hands" and not disabled.hands)
assert(disabled.ammo and equipment.ammo == "Manual Ammo")

command("a lock missing")
expect_message("[AutoLoader](ERROR) Could not find set: missing")
assert(equipment.head == "DT Head" and disabled.head and disabled.body)
command("a lock blank")
expect_message("[AutoLoader](ERROR) Set has no equipment to lock: blank")
assert(disabled.head and disabled.body)
command("a lock")
expect_message("[AutoLoader](ERROR) Usage: gs c a lock <set>")
assert(disabled.head and disabled.body)

saved_sets.dt = nil
command("a lock DT")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.body)
assert(equipment.head == "Idle Head" and equipment.body == "Idle Body")
assert(disabled.ammo and equipment.ammo == "Manual Ammo")

command("auto lock   \"Warrior's Charge\"   ")
expect_message("Lock: warriors_charge")
assert(disabled.feet and equipment.feet == "Ability Feet")
command("autoloader lock warriors_charge")
expect_message("Lock: Off")
assert(not disabled.feet and equipment.feet == "Idle Feet")

command("a lock ring")
expect_message("Lock: ring")
assert(disabled.right_ring and not disabled.left_ring)
assert(equipment.right_ring == "Swap Ring" and equipment.left_ring == "Idle Ring")
assert(saved_sets.ring.left_ring == "Swap Ring" and saved_sets.ring.right_ring == nil)
command("a lock ring")
expect_message("Lock: Off")
assert(not disabled.right_ring)

command("a lock ranged_weapon")
expect_message("Lock: ranged_weapon")
assert(disabled.range and equipment.range == "Lock Gun")
command("a lock aliased_weapon")
expect_message("Lock: aliased_weapon")
assert(disabled.range and equipment.range == "Alias Bow")
assert(disabled.left_ear and equipment.left_ear == "Alias Earring")
command("a lock aliased_weapon")
expect_message("Lock: Off")
assert(not disabled.range and equipment.range == "Idle Bow")
assert(not disabled.left_ear and equipment.left_ear == "Idle Earring")

command("a lock th")
expect_message("Lock: th")
command("a exp")
expect_message("EXP Polling: On")
poll_exp({ hpp = 32 })
expect_message("Lock: exp")
assert(not disabled.head and not disabled.hands)
assert(equipment.head == "Idle Head" and equipment.hands == "Idle Hands")
assert(disabled.back and equipment.back == "Mecistopins Mantle")
assert(disabled.ammo and equipment.ammo == "Manual Ammo")
poll_exp({ hpp = 20 })
assert(#messages == 0, "An active EXP lock should not echo again")
assert(disabled.back and equipment.back == "Mecistopins Mantle")
poll_exp({ hpp = 33 })
expect_message("Lock: Off")
assert(not disabled.back and equipment.back == "Idle Back")

poll_exp({ hpp = 32 })
expect_message("Lock: exp")
command("a unlock")
expect_message("Lock: Off")
assert(not disabled.back and equipment.back == "Idle Back")
command("a lock exp")
expect_message("Lock: exp")
assert(disabled.back and equipment.back == "User EXP Cape")
poll_exp(nil)
assert(#messages == 0, "EXP cleanup must preserve a newer lock with the same name")
assert(disabled.back and equipment.back == "User EXP Cape")

poll_exp({ hpp = 32 })
expect_message("Lock: exp")
assert(disabled.back and equipment.back == "Mecistopins Mantle")
command("a lock cape")
expect_message("Lock: cape")
command("a exp")
expect_message("EXP Polling: Off")
assert(disabled.back and equipment.back == "User Cape")
assert(autoloader.poll.count() == 0 and not prerender)

command("a exp")
expect_message("EXP Polling: On")
poll_exp({ hpp = 32 })
expect_message("Lock: exp")
command("a exp")
assert(#messages == 2 and messages[1] == "EXP Polling: Off" and messages[2] == "Lock: Off")
assert(not disabled.back and equipment.back == "Idle Back")
assert(disabled.ammo and equipment.ammo == "Manual Ammo")
assert(autoloader.poll.count() == 0 and not prerender)

log.mode:set("off")
command("a lock th")
expect_message("Lock: th")
expect_th_lock()
command("a unlock")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands)
assert(equipment.head == "Idle Head" and equipment.hands == "Idle Hands")
assert(disabled.ammo and equipment.ammo == "Manual Ammo")
command("auto unlock")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands and disabled.ammo)
command("autoloader lock th")
expect_message("Lock: th")
expect_th_lock()
command("autoloader unlock")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands and disabled.ammo)
log.mode:set("info")

messages = {}
autoloader.toggle_lock("Warrior's Charge")
flush()
expect_message("Lock: warriors_charge")
assert(disabled.feet and equipment.feet == "Ability Feet")
for _ = 1, 2 do
    messages = {}
    autoloader.clear_lock()
    flush()
    expect_message("Lock: Off")
    assert(not disabled.feet and equipment.feet == "Idle Feet")
    assert(disabled.ammo and equipment.ammo == "Manual Ammo")
end
messages = {}
autoloader.toggle_lock("Warrior's Charge")
flush()
expect_message("Lock: warriors_charge")
messages = {}
autoloader.toggle_lock(nil)
expect_message("[AutoLoader](ERROR) Set name is required.")
assert(disabled.feet and equipment.feet == "Ability Feet")
command("a lock \"Warrior's Charge\"")
expect_message("Lock: Off")
assert(not disabled.feet and equipment.feet == "Idle Feet")

local legacy_set = { head = "Legacy Head", body = empty, left_ring = "Legacy Ring" }
autoloader.equip_lock(legacy_set)
flush()
assert(disabled.head and equipment.head == "Legacy Head")
assert(disabled.left_ring and equipment.left_ring == "Legacy Ring")
assert(not disabled.body, "Empty entries should not be locked")
disabled.body = true -- a manual //gs disable that unlock must leave alone
autoloader.unlock(legacy_set)
assert(disabled.body, "Unlock should only release slots that hold gear")
disabled.body, blocked.body = nil, nil
autoloader.status_refresh()
flush()
assert(not disabled.head and not disabled.left_ring)
assert(equipment.head == "Idle Head" and equipment.left_ring == "Idle Ring")

load_job("THF")
command("th")
expect_message("Lock: th")
expect_th_lock()
command("a lock th")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands)
command("th")
expect_message("Lock: th")
expect_th_lock()
command("a unlock")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands and disabled.ammo)

load_job("COR")
command("th")
expect_message("Lock: th")
expect_th_lock()
command("luzaf")
expect_message("Lock: luzaf")
assert(not disabled.head and not disabled.hands)
assert(disabled.left_ring and equipment.left_ring == "Luzaf's Ring")
command("th")
expect_message("Lock: th")
expect_th_lock()
assert(not disabled.left_ring and equipment.left_ring == "Idle Ring")
command("luzaf")
expect_message("Lock: luzaf")
command("a lock luzaf")
expect_message("Lock: Off")
assert(not disabled.left_ring)
command("luzaf")
expect_message("Lock: luzaf")
command("a unlock")
expect_message("Lock: Off")
assert(not disabled.left_ring and disabled.ammo)

load_job("BLU")
command("learning")
expect_message("Lock: learning")
assert(disabled.head and equipment.head == "Learning Head")
assert(disabled.hands and equipment.hands == "Learning Hands")
assert(not disabled.body and equipment.body == "Idle Body")
precast(spell)
flush()
assert(disabled.head and equipment.head == "Learning Head")
assert(disabled.hands and equipment.hands == "Learning Hands")
assert(equipment.body == "Cast Body")
midcast(spell)
flush()
assert(equipment.head == "Learning Head" and equipment.hands == "Learning Hands")
assert(equipment.body == "Magic Body")
aftercast(spell)
flush()
assert(equipment.head == "Learning Head" and equipment.hands == "Learning Hands")
command("a unlock")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands)
assert(equipment.head == "Idle Head" and equipment.hands == "Idle Hands")
command("learning")
expect_message("Lock: learning")
command("a lock th")
expect_message("Lock: th")
expect_th_lock()
command("learning")
expect_message("Lock: learning")
assert(equipment.head == "Learning Head" and equipment.hands == "Learning Hands")
command("learning")
expect_message("Lock: Off")
assert(not disabled.head and not disabled.hands and disabled.ammo)
assert(equipment.head == "Idle Head" and equipment.hands == "Idle Hands")

command("a lock th")
expect_th_lock()
messages = {}
file_unload()
assert(not disabled.head and not disabled.hands and disabled.ammo)
assert(#messages == 0, "Unloading should release the lock silently")
command("a lock th")
expect_message("Lock: th")
file_unload()

print("set lock tests passed")
