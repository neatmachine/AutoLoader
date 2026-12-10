-- SPDX-License-Identifier: BSD-3-Clause
-- Copyright (c) 2026 NeatMachine

local res = require("resources")
local utils = require("autoloader-utils")
local log = require("autoloader-logger")

local prime = {}
local pending = {}
local sequence
local issued = {}
local poll
local events = {}
local poll_key = "prime_ja"
local action_timeout = 3
local ja_lock = 1

local incapacitating = {
    ["sleep"] = true, ["lullaby"] = true, ["stun"] = true,
    ["petrification"] = true, ["terror"] = true, ["charm"] = true,
    ["charm ii"] = true, ["amnesia"] = true, ["impairment"] = true,
}

local function contains(ids, id)
    for _, value in ipairs(ids or {}) do
        if value == id then return true end
    end
    return false
end

local function is_ws(spell)
    return spell.type == "WeaponSkill"
end

local function matches(spell, action)
    return spell.id == action.id and spell.english == action.name
        and spell.target and spell.target.id == action.target_id
end

local function stop(reason)
    for _, request in ipairs(issued) do
        if request.owner == sequence then request.owner = nil end
    end
    sequence = nil
    poll.unregister(poll_key)
    if reason then log.info("Prime canceled: " .. reason) end
end

function prime.reset()
    pending = {}
    stop()
end

function prime.handle_command(cmd)
    local name = (cmd or ""):match("^%s*(.-)%s*$")
    name = name:match('^"(.-)"$') or name
    if name:lower() == "clear" then
        prime.reset()
        log.info("Prime Cleared")
        return
    elseif name:lower() == "status" then
        local names = {}
        for _, ability in ipairs(pending) do names[#names + 1] = ability.en end
        log.info("Primed: " .. (#names > 0 and table.concat(names, ", ") or "None"))
        return
    end

    local ability
    for _, candidate in pairs(res.job_abilities) do
        if candidate.en:lower() == name:lower() then
            ability = candidate
            break
        end
    end
    if not ability then
        log.info(name == "" and 'Usage: prime "<JA name>" | clear | status'
            or "Unknown job ability: " .. name)
        return
    end

    for i, queued in ipairs(pending) do
        if queued.id == ability.id then
            table.remove(pending, i)
            log.info("Prime Cleared")
            return
        end
    end

    local abilities = windower.ffxi.get_abilities()
    if not abilities or not contains(abilities.job_abilities, ability.id) then
        log.info("Unavailable: " .. ability.en)
        return
    end
    pending[#pending + 1] = ability
    log.info("Primed: " .. ability.en)
end

local function valid_sequence()
    local me = windower.ffxi.get_player()
    local info = windower.ffxi.get_info()
    if not me or me.hp == 0 or not info or not info.logged_in
        or me.id ~= sequence.player_id or info.zone ~= sequence.zone
        or me.main_job_id ~= sequence.main_job_id or me.sub_job_id ~= sequence.sub_job_id
        or (me.status ~= 0 and me.status ~= 1) then
        return false, "player unavailable."
    end
    for _, id in ipairs(me.buffs or {}) do
        local buff = res.buffs[id]
        if buff and incapacitating[buff.en:lower()] then
            return false, buff.en .. "."
        end
    end

    local target = windower.ffxi.get_mob_by_id(sequence.ws.target_id)
    if not target or target.index ~= sequence.target_index or target.hpp == 0
        or (target.id ~= me.id and not target.valid_target) then
        return false, "target lost."
    end
    return true
end

local function valid_ws()
    local me = windower.ffxi.get_player()
    local abilities = windower.ffxi.get_abilities()
    return me and me.tp >= 1000 and abilities and contains(abilities.weapon_skills, sequence.ws.id)
end

local function unavailable(timed_out)
    log.info("Unavailable: " .. sequence.current.en)
    if timed_out then
        sequence.expired[#sequence.expired + 1] = {
            id = sequence.current.id, name = sequence.current.en, target_id = sequence.ability_target,
        }
    end
    for _, request in ipairs(issued) do
        if request.owner == sequence and request.action.id == sequence.current.id then
            request.owner = nil
        end
    end
    sequence.current = nil
    sequence.phase = "ready"
end

local function send_action(kind, id, name, target_id)
    -- GearSwap resolves numeric targets with tonumber and preserves their raw spelling.
    -- Use a distinct spelling so even repeated numeric-target macros cannot claim our dispatch.
    local raw_target = ("0x%X"):format(target_id)
    local used = { [sequence.original_target or ""] = true }
    for _, request in ipairs(issued) do used[request.raw_target] = true end
    while used[raw_target] do raw_target = "0x0" .. raw_target:sub(3) end
    issued[#issued + 1] = {
        owner = sequence, kind = kind, raw_target = raw_target,
        action = { id = id, name = name, target_id = target_id },
    }
    windower.send_command(('input /%s "%s" %s'):format(kind, name, raw_target))
end

local function step(now)
    if not sequence then return end
    local valid, reason = valid_sequence()
    if not valid then stop(reason); return end

    if sequence.phase == "ability" or sequence.phase == "ability_queued" then
        if now >= sequence.deadline then unavailable(true) else return end
    elseif sequence.phase == "ws_queued" or sequence.phase == "ws" then
        if now >= sequence.deadline then stop("weapon skill did not complete.") end
        return
    elseif sequence.phase == "lock" then
        if now < sequence.ready_at then return end
        sequence.phase = "ready"
    end

    local busy, action = midaction()
    if busy then
        local expired = false
        for _, previous in ipairs(sequence.expired) do
            if action and matches(action, previous) then expired = true; break end
        end
        -- A missing aftercast can leave GearSwap's own midaction flag stale.
        if not expired then stop("another action is in progress."); return end
    end

    local abilities = windower.ffxi.get_abilities()
    while sequence.next <= #sequence.abilities do
        local ability = sequence.abilities[sequence.next]
        sequence.next = sequence.next + 1
        local target_id
        if ability.targets.Self then
            target_id = sequence.player_id
        elseif ability.targets.Enemy and sequence.ws.target_id ~= sequence.player_id then
            target_id = sequence.ws.target_id
        end

        if not abilities or not contains(abilities.job_abilities, ability.id) or not target_id then
            log.info("Unavailable: " .. ability.en)
        else
            sequence.current = ability
            sequence.ability_target = target_id
            sequence.phase = "ability_queued"
            sequence.deadline = now + action_timeout
            -- Let GearSwap (and the server) validate cooldowns, charges, and JA-specific costs.
            send_action("ja", ability.id, ability.en, target_id)
            return
        end
    end

    if not valid_ws() then
        stop("weapon skill unavailable.")
        return
    end

    sequence.phase = "ws_queued"
    sequence.deadline = now + action_timeout
    send_action("ws", sequence.ws.id, sequence.ws.name, sequence.ws.target_id)
end

function prime.precast(spell)
    -- Keep canceled dispatches fenced off if their commands reach GearSwap late.
    for i, request in ipairs(issued) do
        if is_ws(spell) == (request.kind == "ws") and matches(spell, request.action)
            and spell.target.raw == request.raw_target then
            table.remove(issued, i)
            local phase = request.kind == "ws" and "ws_queued" or "ability_queued"
            local valid = sequence and sequence == request.owner and sequence.phase == phase
                and valid_sequence() and (request.kind ~= "ws" or valid_ws())
            if not valid then
                cancel_spell()
                if sequence and sequence == request.owner then stop("action unavailable.") end
                return true
            end
            sequence.phase = request.kind == "ws" and "ws" or "ability"
            if request.kind == "ja" then log.info(sequence.current.en) end
            return false
        end
    end

    if sequence then
        if is_ws(spell) then
            cancel_spell()
            return true
        end
        stop("another action was initiated.")
        return false
    end

    if not is_ws(spell) or #pending == 0 then return false end
    local me = windower.ffxi.get_player()
    local info = windower.ffxi.get_info()
    if not me or not info or not spell.target or not spell.target.id then
        prime.reset()
        log.info("Prime canceled: player or target unavailable.")
        return false
    end

    sequence = {
        abilities = pending, next = 1, phase = "ready", expired = {},
        ws = { id = spell.id, name = spell.english, target_id = spell.target.id },
        original_target = spell.target.raw,
        target_index = spell.target.index, player_id = me.id, zone = info.zone,
        main_job_id = me.main_job_id, sub_job_id = me.sub_job_id,
    }
    pending = {}
    cancel_spell()
    -- Never dispatch from inside the intercepted precast/aftercast call stack.
    poll.ensure_registration(poll_key, 0.05, step)
    return true
end

function prime.filtered_action(spell)
    for i, request in ipairs(issued) do
        if matches(spell, request.action) and spell.target.raw == request.raw_target then
            cancel_spell()
            table.remove(issued, i)
            if sequence and sequence == request.owner then
                if request.kind == "ja" then unavailable() else stop("weapon skill unavailable.") end
            end
            return
        end
    end
end

function prime.aftercast(spell)
    if not sequence then return end
    if sequence.phase == "ws" and is_ws(spell) and matches(spell, sequence.ws) then
        stop()
    elseif sequence.phase == "ability" and spell.id == sequence.current.id
        and spell.english == sequence.current.en and spell.target
        and spell.target.id == sequence.ability_target then
        if spell.interrupted then
            unavailable()
        else
            sequence.current = nil
            sequence.phase = "lock"
            -- A confirmed JA still imposes a one-second JA -> JA/WS action lock.
            sequence.ready_at = utils.now() + ja_lock
        end
    end
end

function prime.unload()
    pending, sequence, issued = {}, nil, {}
    if poll then poll.unregister(poll_key) end
    for _, id in ipairs(events) do windower.unregister_event(id) end
    events = {}
end

function prime.initialize(shared_poll)
    prime.unload()
    poll = shared_poll
    for _, event in ipairs({ "zone change", "job change", "logout" }) do
        events[#events + 1] = windower.register_event(event, prime.reset)
    end
    events[#events + 1] = windower.register_event("status change", function(new)
        if new == 2 or new == 3 then prime.reset() end
    end)
end

return prime
