-- SPDX-License-Identifier: BSD-3-Clause
-- Copyright (c) 2026 NeatMachine
-- Run from the repository root: lua5.1 tests/prime.lua
package.path = "./libs/?.lua;" .. package.path

local function equal(actual, expected)
    assert(actual == expected, ("Expected %s, got %s"):format(tostring(expected), tostring(actual)))
end

local function setup()
    for _, module in ipairs({
        "autoloader", "autoloader-prime", "autoloader-utils", "autoloader-logger",
    }) do
        package.loaded[module] = nil
    end
    _G.autoloader, _G.utils, _G.logger = nil, nil, nil
    package.preload.Modes = function()
        _G.M = function(options)
            options.current = options[1]
            function options:set(value) self.current = value end
            function options:contains(value)
                for _, option in ipairs(self) do if option == value then return true end end
                return false
            end
            function options:cycle() self.current = self[2] end
            return options
        end
        return true
    end
    package.loaded.Modes = nil
    package.preload.lists = function()
        _G.L = function(values)
            function values:append(value) self[#self + 1] = value end
            function values:reverse()
                local result = L {}
                for i = #self, 1, -1 do result:append(self[i]) end
                return result
            end
            return values
        end
        return true
    end
    package.loaded.lists = nil

    local env = {
        now = 0, events = {}, next_event = 0, commands = {}, chat = {}, equipment = {},
        dispatched = {}, delivered = 0, canceled = false, busy = false,
        me = { id = 100, index = 1, hp = 1000, hpp = 100, tp = 2000, status = 1,
            main_job_id = 6, sub_job_id = 1, buffs = {} },
        info = { zone = 1, logged_in = true },
        known = { job_abilities = { 44, 76, 32, 149, 35, 208, 264 }, weapon_skills = { 42 } },
    }
    env.target = { id = 200, index = 2, hpp = 100, valid_target = true }
    env.other_target = { id = 300, index = 3, hpp = 100, valid_target = true }
    env.mobs = { [100] = env.me, [200] = env.target, [300] = env.other_target }
    env.resources = {
        job_abilities = {
            [44] = { id = 44, en = "Sneak Attack", recast_id = 64, targets = { Self = true } },
            [76] = { id = 76, en = "Trick Attack", recast_id = 66, targets = { Self = true } },
            [32] = { id = 32, en = "Warcry", recast_id = 2, targets = { Self = true } },
            [149] = { id = 149, en = "Warrior's Charge", recast_id = 6, targets = { Self = true } },
            [35] = { id = 35, en = "Provoke", recast_id = 5, targets = { Enemy = true } },
            [208] = { id = 208, en = "Building Flourish", targets = { Self = true } },
            [264] = { id = 264, en = "Climactic Flourish", targets = { Self = true } },
            [99] = { id = 99, en = "Unavailable JA", targets = { Self = true } },
            [999] = { id = 999, en = "Party JA", targets = { Party = true } },
        },
        buffs = { [7] = { en = "Petrification" }, [16] = { en = "Amnesia" } },
    }
    package.loaded.resources = env.resources
    package.loaded["autoloader-codex"] = {
        CORE_SETS = { idle = {}, movement = {} }, INSTANT_SPELLS = {}, SPELL_CASTING_SETS = {},
        get_base = function(name) return name end,
    }
    package.loaded["autoloader-sets"] = {
        help_topic = {}, get_weapons = function() return {} end,
        build_set = function(names) return { names = names } end,
    }
    _G.player = { status = "Engaged", equipment = {} }
    _G.pet = nil
    _G.equip = function(set) env.equipment[#env.equipment + 1] = set end
    _G.cancel_spell = function() env.canceled = true end
    _G.midaction = function() return env.busy, env.busy_spell end
    _G.windower = {
        send_command = function(command)
            env.commands[#env.commands + 1] = command
            if command:match("^input /ja ") or command:match("^input /ws ") then
                env.dispatched[#env.dispatched + 1] = command
            end
        end,
        add_to_chat = function(color, message)
            env.chat[#env.chat + 1] = message:gsub("\31.", "")
        end,
        register_event = function(name, fn)
            env.next_event = env.next_event + 1
            env.events[env.next_event] = { name = name, fn = fn }
            return env.next_event
        end,
        unregister_event = function(id) env.events[id] = nil end,
        ffxi = {
            get_player = function() return env.me end,
            get_info = function() return env.info end,
            get_abilities = function() return env.known end,
            get_mob_by_id = function(id) return env.mobs[id] end,
            get_mob_by_target = function() return env.current_target or env.target end,
            get_ability_recasts = function() return { [64] = 60 } end,
        },
    }
    env.autoloader = require("autoloader")
    require("autoloader-utils").now = function() return env.now end

    function env:fire(name, ...)
        local callbacks = {}
        for _, event in pairs(self.events) do
            if event.name == name then callbacks[#callbacks + 1] = event.fn end
        end
        for _, fn in ipairs(callbacks) do fn(...) end
    end
    function env:advance(seconds)
        self.now = self.now + seconds
        self:fire("prerender")
    end
    function env:command(command) self_command(command) end
    function env:prime(name) self:command("a prime " .. name) end
    function env:last_message() return self.chat[#self.chat] end
    function env:ws(target, raw)
        target = target or self.target
        return { id = 42, english = "Savage Blade", type = "WeaponSkill", action_type = "Ability",
            target = { id = target.id, index = target.index, raw = raw or "<t>" } }
    end
    function env:precast(spell)
        self.canceled = false
        precast(spell)
        return self.canceled
    end
    function env:deliver(filtered)
        self.delivered = self.delivered + 1
        local command = assert(self.dispatched[self.delivered], "No dispatched action to deliver")
        local kind, name, raw_target = command:match('^input /(%S+) "(.-)" (%S+)$')
        local target = assert(tonumber(raw_target), command)
        local spell
        if kind == "ws" then
            spell = self:ws(self.mobs[target], raw_target)
        else
            local ability
            for _, candidate in pairs(self.resources.job_abilities) do
                if candidate.en == name then ability = candidate end
            end
            spell = { id = assert(ability).id, english = name, type = "JobAbility", action_type = "Ability",
                target = { id = target, index = self.mobs[target].index, raw = raw_target } }
        end
        if filtered then
            self.canceled = false
            filtered_action(spell)
            assert(self.canceled)
            return spell
        end
        return spell, self:precast(spell)
    end
    function env:complete(spell, interrupted)
        spell.interrupted = interrupted
        aftercast(spell)
    end
    function env:start(name)
        self:prime(name or '"Sneak Attack"')
        assert(self:precast(self:ws()))
        self:advance(0.06)
    end
    function env:finish_ja()
        local spell, canceled = self:deliver()
        assert(not canceled)
        self:complete(spell)
        self:advance(1.01)
        return spell
    end
    function env:message_count(message)
        local count = 0
        for _, line in ipairs(self.chat) do if line == "[AutoLoader] " .. message then count = count + 1 end end
        return count
    end
    return env
end

local count = 0
local function test(name, fn)
    local ok, err = pcall(fn, setup())
    if not ok then error(name .. ": " .. tostring(err), 0) end
    count = count + 1
    print("ok - " .. name)
end

test("quoted names, apostrophes, single words, and command aliases", function(e)
    e:command('auto prime "Sneak Attack"')
    e:command('autoloader prime "Warrior\'s Charge"')
    e:prime('"Warcry"')
    equal(#e.dispatched, 0)
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: Sneak Attack, Warrior's Charge, Warcry")
    e:prime("Warcry")
    equal(e:last_message(), "[AutoLoader] Prime Cleared")
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: Sneak Attack, Warrior's Charge")
end)

test("priming ignores recasts and never expires", function(e)
    e:prime('"Sneak Attack"')
    e:advance(100000)
    equal(#e.dispatched, 0)
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: Sneak Attack")
end)

test("unknown and unlearned abilities cannot be primed", function(e)
    e:prime('"No Such JA"')
    equal(e:last_message(), "[AutoLoader] Unknown job ability: No Such JA")
    e:prime('"Unavailable JA"')
    equal(e:last_message(), "[AutoLoader] Unavailable: Unavailable JA")
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: None")
    equal(#e.dispatched, 0)
end)

test("clear removes all pending primes with exactly one cancellation message", function(e)
    e:prime('"Sneak Attack"')
    e:prime('"Trick Attack"')
    e:prime("clear")
    equal(e:last_message(), "[AutoLoader] Prime Cleared")
    equal(e:message_count("Prime Cleared"), 1)
    assert(not e:precast(e:ws()))
    e:advance(1)
    equal(#e.dispatched, 0)
end)

test("ordinary actions and non-death status changes leave primes pending", function(e)
    e:prime("Warcry")
    assert(not e:precast({ english = "Fire", id = 10, type = "BlackMagic", action_type = "Magic" }))
    e:fire("status change", 0, 1)
    e:advance(100)
    equal(#e.dispatched, 0)
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: Warcry")
end)

test("normal WS and magic hooks and equipment remain unchanged", function(e)
    local before, after = 0, 0
    _G.before_precast = function() before = before + 1 end
    _G.after_precast = function() after = after + 1 end
    assert(not e:precast(e:ws()))
    equal(before, 1)
    equal(after, 1)
    equal(table.concat(e.equipment[1].names, ","), "precast.weaponskill,precast.ws,weaponskill,ws,savage_blade,precast.savage_blade")
    e:complete(e:ws())
    equal(#e.equipment, 2)
    assert(not e:precast({ english = "Fire", id = 10, type = "BlackMagic", action_type = "Magic" }))
    equal(before, 2)
    equal(after, 2)
    equal(#e.dispatched, 0)
end)

test("confirmed JA, action lock, original target, normal gear, and silent one-shot consumption", function(e)
    e:start()
    equal(e.dispatched[1], 'input /ja "Sneak Attack" 0x64')
    local ja, canceled = e:deliver()
    assert(not canceled)
    equal(e:last_message(), "[AutoLoader] Sneak Attack")
    equal(table.concat(e.equipment[1].names, ","), "sneak_attack,precast.sneak_attack")
    e:advance(0.5)
    equal(#e.dispatched, 1)
    e:complete(ja)
    e:advance(0.99)
    equal(#e.dispatched, 1)
    e.current_target = e.other_target
    e:advance(0.06)
    equal(e.dispatched[2], 'input /ws "Savage Blade" 0xC8')
    local ws
    ws, canceled = e:deliver()
    assert(not canceled)
    equal(table.concat(e.equipment[#e.equipment].names, ","), "precast.weaponskill,precast.ws,weaponskill,ws,savage_blade,precast.savage_blade")
    e:complete(ws)
    equal(e.autoloader.poll.count(), 0)
    equal(#e.chat, 2)
    assert(not e:precast(e:ws()))
    e:advance(10)
    equal(#e.dispatched, 2)
end)

test("multiple JA types execute in priming order", function(e)
    e:prime('"Climactic Flourish"')
    e:prime('"Building Flourish"')
    assert(e:precast(e:ws()))
    e:advance(0.06)
    e:finish_ja()
    equal(e.dispatched[2], 'input /ja "Building Flourish" 0x64')
    e:finish_ja()
    equal(e.dispatched[3], 'input /ws "Savage Blade" 0xC8')
    local ws, canceled = e:deliver()
    assert(not canceled)
    e:complete(ws)
    equal(#e.chat, 4)
end)

test("toggling off one JA preserves the order of the remainder", function(e)
    e:prime('"Sneak Attack"')
    e:prime('"Trick Attack"')
    e:prime("Warcry")
    e:prime('"Trick Attack"')
    equal(e:last_message(), "[AutoLoader] Prime Cleared")
    e:prime('"Trick Attack"')
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: Sneak Attack, Warcry, Trick Attack")
end)

test("unavailable JA is skipped while remaining JA and WS continue", function(e)
    e:prime('"Sneak Attack"')
    e:prime('"Trick Attack"')
    e.known.job_abilities = { 76 }
    assert(e:precast(e:ws()))
    e:advance(0.06)
    equal(e.dispatched[1], 'input /ja "Trick Attack" 0x64')
    equal(e:message_count("Unavailable: Sneak Attack"), 1)
    e:finish_ja()
    equal(e.dispatched[2], 'input /ws "Savage Blade" 0xC8')
end)

test("server-rejected JA continues without retries or an unnecessary success lock", function(e)
    e:prime('"Sneak Attack"')
    e:prime('"Trick Attack"')
    assert(e:precast(e:ws()))
    e:advance(0.06)
    local ja = e:deliver()
    e:complete(ja, true)
    equal(e:last_message(), "[AutoLoader] Unavailable: Sneak Attack")
    e:advance(0.06)
    equal(e.dispatched[2], 'input /ja "Trick Attack" 0x64')
    e:finish_ja()
    equal(e.dispatched[3], 'input /ws "Savage Blade" 0xC8')
end)

test("missing completion times out once and does not block the original WS", function(e)
    e:start()
    e:deliver()
    e:advance(3.01)
    equal(e:message_count("Unavailable: Sneak Attack"), 1)
    equal(e.dispatched[2], 'input /ws "Savage Blade" 0xC8')
    local ws = e:deliver()
    e:complete(ws)
    e:advance(10)
    equal(#e.dispatched, 2)
    equal(e.autoloader.poll.count(), 0)
end)

test("a command filtered before precast times out and late JA dispatch is canceled", function(e)
    e:start()
    e:advance(3.01)
    equal(e.dispatched[2], 'input /ws "Savage Blade" 0xC8')
    local _, canceled = e:deliver()
    assert(canceled)
    local ws
    ws, canceled = e:deliver()
    assert(not canceled)
    e:complete(ws)
    equal(e:message_count("Sneak Attack"), 0)
end)

test("GearSwap-filtered JA advances immediately through the remaining queue", function(e)
    e:prime('"Sneak Attack"')
    e:prime('"Trick Attack"')
    assert(e:precast(e:ws()))
    e:advance(0.06)
    e:deliver(true)
    equal(e:last_message(), "[AutoLoader] Unavailable: Sneak Attack")
    e:advance(0.06)
    equal(e.dispatched[2], 'input /ja "Trick Attack" 0x64')
    e:finish_ja()
    local ws, canceled = e:deliver()
    assert(not canceled)
    e:complete(ws)
end)

test("a stale GearSwap midaction flag for a timed-out JA cannot block the queue", function(e)
    e:prime('"Sneak Attack"')
    e:prime('"Trick Attack"')
    assert(e:precast(e:ws()))
    e:advance(0.06)
    e.busy_spell = e:deliver()
    e.busy = true
    e:advance(3.01)
    equal(e.dispatched[2], 'input /ja "Trick Attack" 0x64')
    e:finish_ja()
    equal(e.dispatched[3], 'input /ws "Savage Blade" 0xC8')
end)

test("a genuinely unrelated midaction cancels instead of being ignored", function(e)
    e:start()
    e.busy_spell = { id = 1, english = "Cure", target = { id = 100 } }
    e.busy = true
    e:advance(3.01)
    equal(#e.dispatched, 1)
    equal(e.autoloader.poll.count(), 0)
end)

for _, raw in ipairs({ "200", "0xC8", "<stnpc>" }) do
    test("repeated " .. raw .. " WS inputs cannot claim or duplicate the generated WS", function(e)
        e:prime('"Sneak Attack"')
        assert(e:precast(e:ws(e.target, raw)))
        e:advance(0.06)
        e:finish_ja()
        for _ = 1, 5 do assert(e:precast(e:ws(e.target, raw))) end
        local ws, canceled = e:deliver()
        assert(not canceled)
        equal(ws.target.id, 200)
        e:complete(ws)
        equal(#e.dispatched, 2)
    end)
end

test("a late canceled dispatch cannot cancel or advance a newer sequence", function(e)
    e:start()
    e:prime("clear")
    e:prime("Warcry")
    assert(e:precast(e:ws()))
    e:advance(0.06)
    local _, canceled = e:deliver()
    assert(canceled)
    e:finish_ja()
    equal(e.dispatched[3], 'input /ws "Savage Blade" 0xC8')
    local ws
    ws, canceled = e:deliver()
    assert(not canceled)
    e:complete(ws)
    equal(e:message_count("Sneak Attack"), 0)
end)

test("rapid repeated WS inputs neither overlap nor recursively consume new primes", function(e)
    e:start()
    e:prime("Warcry")
    for _ = 1, 10 do assert(e:precast(e:ws())) end
    e:finish_ja()
    for _ = 1, 10 do assert(e:precast(e:ws())) end
    local ws, canceled = e:deliver()
    assert(not canceled)
    for _ = 1, 10 do assert(e:precast(e:ws())) end
    e:complete(ws)
    equal(#e.dispatched, 2)
    e:prime("status")
    equal(e:last_message(), "[AutoLoader] Primed: Warcry")
end)

test("enemy-targeted JAs use the captured WS target", function(e)
    e:start("Provoke")
    equal(e.dispatched[1], 'input /ja "Provoke" 0xC8')
    e:finish_ja()
    equal(e.dispatched[2], 'input /ws "Savage Blade" 0xC8')
end)

test("JAs without a safe implicit target are skipped", function(e)
    e.known.job_abilities[#e.known.job_abilities + 1] = 999
    e:start('"Party JA"')
    equal(e:last_message(), "[AutoLoader] Unavailable: Party JA")
    equal(e.dispatched[1], 'input /ws "Savage Blade" 0xC8')
end)

for _, event in ipairs({ "zone change", "job change", "logout", "death" }) do
    test(event .. " clears pending primes", function(e)
        e:prime('"Sneak Attack"')
        if event == "death" then e:fire("status change", 2) else e:fire(event) end
        e:prime("status")
        equal(e:last_message(), "[AutoLoader] Primed: None")
        assert(not e:precast(e:ws()))
        e:advance(1)
        equal(#e.dispatched, 0)
    end)

    test(event .. " cancels an active sequence", function(e)
        e:start()
        local ja = e:deliver()
        if event == "death" then e:fire("status change", 2) else e:fire(event) end
        e:complete(ja)
        e:advance(5)
        equal(#e.dispatched, 1)
        equal(e.autoloader.poll.count(), 0)
    end)
end

for _, change in ipairs({ "target disappears", "target dies", "target index changes", "target invalid",
    "TP lost", "WS unavailable", "player dies", "player incapacitated", "job changes", "zone changes" }) do
    test(change .. " prevents WS resumption", function(e)
        e:start()
        local ja = e:deliver()
        e:complete(ja)
        if change == "target disappears" then e.mobs[200] = nil
        elseif change == "target dies" then e.target.hpp = 0
        elseif change == "target index changes" then e.target.index = 9
        elseif change == "target invalid" then e.target.valid_target = false
        elseif change == "TP lost" then e.me.tp = 0
        elseif change == "WS unavailable" then e.known.weapon_skills = {}
        elseif change == "player dies" then e.me.hp = 0
        elseif change == "player incapacitated" then e.me.buffs = { 7 }
        elseif change == "job changes" then e.me.main_job_id = 1
        elseif change == "zone changes" then e.info.zone = 2 end
        e:advance(1.01)
        equal(#e.dispatched, 1)
        equal(e.autoloader.poll.count(), 0)
    end)
end

test("clear cancels an already queued WS rather than letting it execute later", function(e)
    e:start()
    e:finish_ja()
    e:prime("clear")
    local _, canceled = e:deliver()
    assert(canceled)
    equal(e:last_message(), "[AutoLoader] Prime Cleared")
    equal(e.autoloader.poll.count(), 0)
end)

test("clear cancels an already queued JA", function(e)
    e:start()
    e:prime("clear")
    local _, canceled = e:deliver()
    assert(canceled)
    e:advance(5)
    equal(#e.dispatched, 1)
    equal(e:message_count("Sneak Attack"), 0)
end)

test("WS validity is checked again when the queued command reaches precast", function(e)
    e:start()
    e:finish_ja()
    e.me.tp = 0
    local _, canceled = e:deliver()
    assert(canceled)
    equal(e.autoloader.poll.count(), 0)
end)

test("GearSwap-filtered WS releases the pipeline without a retry", function(e)
    e:start()
    e:finish_ja()
    e:deliver(true)
    equal(e.autoloader.poll.count(), 0)
    e:advance(10)
    equal(#e.dispatched, 2)
    assert(not e:precast(e:ws()))
end)

test("unrelated manual actions cancel the sequence without blocking that action", function(e)
    e:start()
    local ja = e:deliver()
    e:complete(ja)
    assert(not e:precast({ english = "Fire", id = 10, type = "BlackMagic", action_type = "Magic" }))
    e:advance(2)
    equal(#e.dispatched, 1)
end)

test("missing WS aftercast releases the pipeline", function(e)
    e:start()
    e:finish_ja()
    e:deliver()
    e:advance(3.01)
    equal(e.autoloader.poll.count(), 0)
    assert(not e:precast(e:ws()))
    equal(#e.dispatched, 2)
end)

test("prime progression cannot be blocked by custom aftercast hooks", function(e)
    _G.before_aftercast = function() return true end
    e:start()
    e:finish_ja()
    equal(e.dispatched[2], 'input /ws "Savage Blade" 0xC8')
end)

test("prime cleanup leaves other shared polling tasks running", function(e)
    local ticks = 0
    e.autoloader.poll.ensure_registration("other", 0.1, function() ticks = ticks + 1 end)
    e:start()
    e:finish_ja()
    local ws = e:deliver()
    e:complete(ws)
    equal(e.autoloader.poll.count(), 1)
    local previous = ticks
    e:advance(1)
    assert(ticks > previous)
end)

test("logger verbosity is respected and unloading unregisters all prime hooks", function(e)
    require("autoloader-logger").mode:set("off")
    e:prime("Warcry")
    equal(#e.chat, 0)
    assert(e:precast(e:ws()))
    e:advance(0.06)
    file_unload()
    equal(e.autoloader.poll.count(), 0)
    equal(next(e.events), nil)
    e:advance(10)
    equal(#e.dispatched, 1)
end)

print(("Passed %d Prime JA regression tests."):format(count))
