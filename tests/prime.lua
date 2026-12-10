-- SPDX-License-Identifier: BSD-3-Clause
-- Run from the repository root: lua5.1 tests/prime.lua
package.path = "./libs/?.lua;" .. package.path

local function setup()
    for _, name in ipairs({ "autoloader", "autoloader-utils", "autoloader-logger" }) do package.loaded[name] = nil end
    autoloader, utils, logger, buffactive, pet = nil, nil, nil, {}, nil
    M = function(values)
        values.current = values[1]
        function values:set(value) self.current = value end
        return values
    end
    L = function(values)
        function values:append(value) self[#self + 1] = value end
        function values:reverse()
            local reversed = L {}
            for i = #self, 1, -1 do reversed:append(self[i]) end
            return reversed
        end
        return values
    end
    package.loaded.Modes, package.loaded.lists = true, true
    local e = { now = 0, events = {}, commands = {}, chat = {}, gear = {}, next_event = 0,
        me = { id = 100, hp = 1000, tp = 2000, status = 1, main_job_id = 6, sub_job_id = 1 },
        target = { id = 200, index = 2, hpp = 100, valid_target = true },
        info = { zone = 1, logged_in = true },
        known = { job_abilities = { 44, 76, 32, 149 }, weapon_skills = { 42 } } }
    player = { id = 100, status = "Engaged", equipment = {} }
    local abilities = {}
    for id, name in pairs({ [44] = "Sneak Attack", [76] = "Trick Attack", [32] = "Warcry",
        [149] = "Warrior's Charge", [99] = "Unavailable JA" }) do
        abilities[id] = { id = id, en = name, targets = { Self = true } }
    end
    package.loaded.resources = { job_abilities = abilities }
    package.loaded["autoloader-codex"] = {
        CORE_SETS = { idle = {} }, INSTANT_SPELLS = {}, get_base = function(name) return name end }
    package.loaded["autoloader-sets"] = { help_topic = {}, build_set = function(names) return names end }
    equip = function(set) e.gear[#e.gear + 1] = set end
    cancel_spell = function() e.canceled = true end
    windower = {
        send_command = function(command) e.commands[#e.commands + 1] = command end,
        add_to_chat = function(_, message) e.chat[#e.chat + 1] = message:gsub("\31.", "") end,
        register_event = function(name, fn)
            e.next_event = e.next_event + 1
            e.events[e.next_event] = { name, fn }
            return e.next_event
        end,
        unregister_event = function(id) e.events[id] = nil end,
        ffxi = {
            get_player = function() return e.me end, get_info = function() return e.info end,
            get_abilities = function() return e.known end,
            get_mob_by_id = function(id) return id == 100 and e.me or id == 200 and e.target end,
        },
    }
    e.auto = require("autoloader")
    utils.now = function() return e.now end
    function e:prime(name) self_command("a prime " .. name) end
    function e:message(text) assert(self.chat[#self.chat] == "[AutoLoader] " .. text, self.chat[#self.chat]) end
    function e:fire(name, ...)
        local callbacks = {}
        for _, event in pairs(self.events) do if event[1] == name then callbacks[#callbacks + 1] = event[2] end end
        for _, fn in ipairs(callbacks) do fn(...) end
    end
    function e:tick(seconds) self.now = self.now + (seconds or 0.06); self:fire("prerender") end
    function e:ws()
        return { id = 42, english = "Savage Blade", type = "WeaponSkill",
            target = { id = 200, index = 2, raw = "<t>" } }
    end
    function e:cast(spell) self.canceled = false; precast(spell); return self.canceled end
    function e:deliver(filtered)
        local kind, name, target = self.commands[#self.commands]:match('input /(%S+) "(.-)" (%d+)')
        local id = kind == "ws" and 42
        for _, ability in pairs(abilities) do if ability.en == name then id = ability.id end end
        local spell = { id = id, english = name, type = kind == "ws" and "WeaponSkill" or "JobAbility",
            target = { id = tonumber(target), raw = target } }
        self.canceled = false
        if filtered then filtered_action(spell) else precast(spell) end
        return spell, self.canceled
    end
    return e
end

local count = 0
local function test(name, fn)
    fn(setup())
    count = count + 1
    print("ok - " .. name)
end

test("quoted names, apostrophes, toggling, status, and job validation", function(e)
    e:prime('"Sneak Attack"'); e:prime('"Warrior\'s Charge"'); e:prime('"Warcry"')
    e:prime("status"); e:message("Primed: Sneak Attack, Warrior's Charge, Warcry")
    e:prime("Warcry"); e:message("Prime Cleared")
    e:prime("clear"); e:message("Prime Cleared")
    e:prime("Warcry"); e:prime("status"); e:message("Primed: Warcry")
    e:prime('"Unavailable JA"'); e:message("Unavailable: Unavailable JA")
    e:prime("unknown"); e:message("Unknown job ability: unknown")
    e:tick(10000); assert(#e.commands == 0)
end)

test("ordered one-shot execution preserves target, lock, chat, and equipment", function(e)
    assert(not e:cast(e:ws())); assert(#e.gear == 1)
    e:prime('"Sneak Attack"'); e:prime('"Trick Attack"')
    assert(e:cast(e:ws())); e:tick()
    for _, name in ipairs({ "Sneak Attack", "Trick Attack" }) do
        local ja, canceled = e:deliver()
        assert(not canceled); e:message(name)
        assert(e.gear[#e.gear][1] == utils.sanitize_spell_name(name))
        for _ = 1, 5 do assert(e:cast(e:ws())) end
        local sent = #e.commands
        e:tick(0.5); assert(#e.commands == sent)
        aftercast(ja); e:tick(0.9); assert(#e.commands == sent); e:tick(0.11)
    end
    assert(e.commands[#e.commands] == 'input /ws "Savage Blade" 200')
    local ws, canceled = e:deliver()
    assert(not canceled and ws.target.id == 200)
    aftercast(ws); assert(e.auto.poll.count() == 0 and #e.chat == 4)
    assert(not e:cast(e:ws()))
end)

for _, failure in ipairs({ "interrupted", "filtered", "timeout", "unlearned" }) do
    test(failure .. " JA does not block the original WS", function(e)
        e:prime('"Sneak Attack"')
        if failure == "unlearned" then e.known.job_abilities = {} end
        assert(e:cast(e:ws())); e:tick()
        if failure == "interrupted" then local ja = e:deliver(); ja.interrupted = true; aftercast(ja)
        elseif failure == "filtered" then local _, canceled = e:deliver(true); assert(canceled)
        elseif failure == "timeout" then e:tick(3.1) end
        e:tick(); e:message("Unavailable: Sneak Attack")
        assert(e.commands[#e.commands] == 'input /ws "Savage Blade" 200')
    end)
end

for _, event in ipairs({ "zone change", "job change", "logout", "status change", "clear" }) do
    test(event .. " clears state and cancels already queued commands", function(e)
        e:prime("Warcry"); assert(e:cast(e:ws())); e:tick()
        if event == "clear" then e:prime("clear"); e:message("Prime Cleared") else e:fire(event, 2) end
        local _, canceled = e:deliver(); assert(canceled)
        e:tick(10); assert(#e.commands == 1 and e.auto.poll.count() == 0)
        e:prime("status"); e:message("Primed: None")
    end)
end

for _, invalid in ipairs({ "target", "TP", "death", "incapacitated" }) do
    test(invalid .. " cancels safely before resuming the WS", function(e)
        e:prime("Warcry"); assert(e:cast(e:ws())); e:tick()
        local ja = e:deliver(); aftercast(ja)
        if invalid == "target" then e.target = nil elseif invalid == "TP" then e.me.tp = 0
        elseif invalid == "death" then e.me.hp = 0 else buffactive["Stun"] = true end
        e:tick(1.1); assert(#e.commands == 1 and e.auto.poll.count() == 0)
    end)
end

print(("Passed %d Prime JA checks."):format(count))
