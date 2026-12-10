-- Run from the repository root: lua tests/ready.lua
package.path = "./libs/?.lua;" .. package.path

local now, registrations = 0, 0
local events, messages, errors = {}, {}, {}
local info, current_player = { logged_in = true }, {}
local ability_recasts, spell_recasts = {}, {}

M = function(options) return { current = options[1] } end
S = function(values) return values end
package.preload.Modes = function() end
package.preload.lists = function() end
package.preload["autoloader-sets"] = function() return { help_topic = {} } end
package.preload["autoloader-logger"] = function()
    return {
        info = function(message) messages[#messages + 1] = message end,
        error = function(message) errors[#errors + 1] = message end,
        debug = function() end,
    }
end

local function resource_table(entries)
    function entries:with(attribute, value)
        local matches = type(value) == "function" and value or function(actual) return actual == value end
        for _, entry in pairs(self) do
            if type(entry) == "table" and matches(entry[attribute]) then return entry end
        end
    end
    return entries
end

package.preload.resources = function()
    return {
        job_abilities = resource_table {
            { id = 16, en = "Mighty Strikes", recast_id = 0 },
            { id = 31, en = "Berserk", recast_id = 1 },
            { id = 149, en = "Warrior's Charge", recast_id = 6 },
            { id = 184, en = "Drain Samba", recast_id = 216 },
            { id = 187, en = "Aspir Samba", recast_id = 216 },
        },
        spells = resource_table { { id = 4, en = "Cure IV", recast_id = 4 } },
    }
end

windower = {
    ffxi = {
        get_info = function() return info end,
        get_player = function() return current_player end,
        get_ability_recasts = function() return ability_recasts end,
        get_spell_recasts = function() return spell_recasts end,
    },
    register_event = function(event, handler)
        assert(event == "prerender", "Ready must reuse the shared poller")
        registrations = registrations + 1
        events[registrations] = handler
        return registrations
    end,
    unregister_event = function(id)
        assert(events[id], "Event already unregistered")
        events[id] = nil
    end,
    send_command = function() error("Ready must not send commands") end,
}
equip = function() error("Ready must not equip gear") end
enable = function() error("Ready must not unlock gear") end
disable = function() error("Ready must not lock gear") end

local autoloader = require("autoloader")
require("autoloader-utils").now = function() return now end

local function tick(time)
    now = time
    for _, handler in pairs(events) do handler() end
    assert(#errors == 0, table.concat(errors, "\n"))
end

local function expect_ready(...)
    local expected = { ... }
    table.sort(messages)
    table.sort(expected)
    assert(table.concat(messages, "\n") == table.concat(expected, "\n"),
        "Unexpected reminders: " .. table.concat(messages, ", "))
    messages = {}
end

local passed = 0
local function test(name, fn)
    file_unload()
    assert(next(events) == nil, "Unload left a callback registered")
    now, registrations = 0, 0
    messages, errors = {}, {}
    ability_recasts, spell_recasts = {}, {}
    info, current_player = { logged_in = true }, {}
    fn()
    passed = passed + 1
    print("ok - " .. name)
end

test("quoted, unquoted and case-insensitive names; simultaneous actions", function()
    ability_recasts, spell_recasts = { [1] = 0, [6] = 0 }, { [4] = 0 }
    self_command("a ready Berserk")
    self_command("auto ready \"Warrior's Charge\"")
    self_command('autoloader ready "cUrE iV"')
    assert(autoloader.poll.count() == 1 and registrations == 1)
    tick(14)
    expect_ready()
    tick(15)
    expect_ready("Berserk Ready", "Warrior's Charge Ready", "Cure IV Ready")
    tick(30)
    expect_ready("Berserk Ready", "Warrior's Charge Ready", "Cure IV Ready")
    self_command('a ready "bErSeRk"')
    self_command("a ready \"WARRIOR'S CHARGE\"")
    self_command("a ready Cure IV")
    assert(autoloader.poll.count() == 0 and next(events) == nil)
    tick(45)
    expect_ready()
end)

test("cooldowns stay silent and reminders resume without rearming", function()
    self_command("a ready Berserk")
    ability_recasts[1] = 30
    tick(15)
    expect_ready()
    ability_recasts[1] = 0
    tick(30)
    expect_ready("Berserk Ready")
    tick(45)
    expect_ready("Berserk Ready")
    ability_recasts[1] = 20
    tick(60)
    expect_ready()
    ability_recasts[1] = 0
    tick(75)
    expect_ready("Berserk Ready")
end)

test("adding and removing actions does not postpone the shared cadence", function()
    ability_recasts, spell_recasts = { [1] = 0 }, { [4] = 0 }
    self_command('a ready "Berserk"')
    tick(14)
    self_command('a ready "Cure IV"')
    tick(15)
    expect_ready("Berserk Ready", "Cure IV Ready")
    tick(20)
    expect_ready()
    self_command("a ready Berserk")
    tick(30)
    expect_ready("Cure IV Ready")
    assert(autoloader.poll.count() == 1 and registrations == 1)
end)

test("resource recast IDs support shared timers and timer zero", function()
    ability_recasts = { [0] = 0, [184] = 0, [187] = 0, [216] = 30 }
    self_command('a ready "Drain Samba"')
    self_command('a ready "Aspir Samba"')
    self_command('a ready "Mighty Strikes"')
    tick(15)
    expect_ready("Mighty Strikes Ready")
    ability_recasts[216] = 0
    tick(30)
    expect_ready("Drain Samba Ready", "Aspir Samba Ready", "Mighty Strikes Ready")
    self_command('a ready "Drain Samba"')
    tick(45)
    expect_ready("Aspir Samba Ready", "Mighty Strikes Ready")
end)

test("missing and invalid recast data never reports readiness", function()
    self_command("a ready Berserk")
    self_command('a ready "Cure IV"')
    for _, recasts in ipairs({ false, "invalid", 42, {} }) do
        ability_recasts, spell_recasts = recasts, recasts
        tick(now + 15)
        expect_ready()
    end
    ability_recasts, spell_recasts = nil, nil
    tick(now + 15)
    expect_ready()
    for _, value in ipairs({ "0", false, -1, 0 / 0, 0.1 }) do
        ability_recasts, spell_recasts = { [1] = value }, { [4] = value }
        tick(now + 15)
        expect_ready()
    end
    ability_recasts, spell_recasts = { [1] = 0 }, { [4] = 0 }
    tick(now + 15)
    expect_ready("Berserk Ready", "Cure IV Ready")
end)

test("zoning and logout pause reminders; job-file reload removes callbacks", function()
    ability_recasts[1] = 0
    self_command("a ready Berserk")
    info.logged_in = false
    tick(15)
    expect_ready()
    info, current_player = { logged_in = true }, nil
    tick(30)
    expect_ready()
    info = nil
    tick(45)
    expect_ready()
    info, current_player = { logged_in = true }, {}
    tick(60)
    expect_ready("Berserk Ready")
    local old_poll = autoloader.poll
    file_unload()
    package.loaded.autoloader = nil
    require("autoloader")
    assert(old_poll.count() == 0 and autoloader.poll.count() == 0 and next(events) == nil)
    tick(75)
    expect_ready()
    self_command("a ready Berserk")
    tick(90)
    expect_ready("Berserk Ready")
    assert(autoloader.poll.count() == 1 and registrations == 2)
end)

test("ready toggles do not stop other polling tasks", function()
    local runs = 0
    autoloader.poll.ensure_registration("other", 1, function() runs = runs + 1 end)
    self_command("a ready Berserk")
    assert(autoloader.poll.count() == 2 and registrations == 1)
    self_command('a ready "Berserk"')
    assert(autoloader.poll.count() == 1 and next(events) ~= nil)
    tick(1)
    assert(runs == 1)
    autoloader.poll.unregister("other")
    assert(next(events) == nil)
end)

test("invalid names report errors without starting a poll", function()
    self_command("a ready")
    self_command('a ready ""')
    self_command('a ready "Not a real action"')
    assert(#errors == 3 and autoloader.poll.count() == 0 and next(events) == nil)
    expect_ready()
end)

file_unload()
print(("Ready: %d tests passed"):format(passed))
