local log = require("autoloader-logger")
local codex = require("autoloader-codex")
local utils = require("autoloader-utils")
local autoloader = require("autoloader")

local res = require("resources")

include('Modes.lua')

-- R1+Up = ^F7
-- R1+Down = ^F8
-- R1+Left = ^F9
-- R1+Right = ^F10

-- R1+L1+Up = !F7
-- R1+L1+Down = !F8
-- R1+L1+Left = !F9
-- R1+L1+Right = !F10


local common_job = {}

local _element_mode = M {}
local _status_mode = M {}
local _auto_downgrade_cure_mode = M {"off", "on"}
_auto_downgrade_cure_mode:set("on")
autoloader.lockstyle = player.main_job_id
autoloader.macro_book = player.main_job_id

local _unpack = table.unpack or unpack
do
    local ELEMENT_ORDER = {
        "fire",
        "ice",
        "wind",
        "earth",
        "thunder",
        "water",
        "light",
        "dark",
    }

    local STATUS_ORDER = {
        "amnesia",
        "blind",
        "curse",
        "paralysis",
        "petrification",
        "plague",
        "poison",
        "silence",
        "sleep",
    }

    local function ordered_keys_from(table_data, order_list)
        local keys = {}

        if type(table_data) ~= "table" then
            return keys
        end

        -- First, take keys that appear in the explicit order list
        for _, key in ipairs(order_list) do
            if table_data[key] ~= nil then
                keys[#keys + 1] = key
            end
        end

        -- Then, append any extra keys that exist in the table but
        -- weren't listed in the order list (so it's future-proof-ish)
        local seen = {}
        for _, k in ipairs(keys) do
            seen[k] = true
        end

        for k, _ in pairs(table_data) do
            if not seen[k] then
                keys[#keys + 1] = k
            end
        end

        return keys
    end

    local element_keys = ordered_keys_from(codex.ELEMENT_SPELLS or {}, ELEMENT_ORDER)
    local status_keys  = ordered_keys_from(codex.STATUS_SPELLS or {}, STATUS_ORDER)

    if _element_mode and type(_element_mode.options) == "function" then
        if #element_keys > 0 then
            _element_mode:options(_unpack(element_keys))
        end
    end

    if _status_mode and type(_status_mode.options) == "function" then
        if #status_keys > 0 then
            _status_mode:options(_unpack(status_keys))
        end
    end
end

local is_rpt = true
local last_run = nil
function common_job.handle_repeat(cmd)
    autoloader.poll.unregister("rpt")

    if cmd == "off" then return end

    local delay_s = 3
    autoloader.poll.ensure_registration("rpt", delay_s, function(now)
        if not is_rpt then return end

        if last_run == nil then
            last_run = now
            return
        end
        if now - last_run > delay_s then
            last_run = now
            if delay_s == 5 then
                delay_s = 3
                windower.send_command("input " .. cmd)
                return
            end
            if delay_s == 3 then
                delay_s = 5
                windower.send_command("input " .. cmd)
                return
            end
        end
    end)
end

local utsu_ni_id       = utsusemi_ni_id or codex.get_spell_name("Utsusemi: Ni")
local utsu_ichi_id     = utsusemi_ichi_id or codex.get_spell_name("Utsusemi: Ichi")
local COPY_IMAGE_NAMES = { 'Copy Image', 'Copy Image (2)', 'Copy Image (3)', 'Copy Image (4)' }
local COPY_IMAGE_IDS   = { 66, 444, 445, 446 }
local function utsusemi_ichi_cancel_shadow()
    local cancelled = false
    for i, name in ipairs(COPY_IMAGE_NAMES) do
        if buffactive[name] then
            cancelled = true
            windower.send_command("input /cancel " ..
                tostring(COPY_IMAGE_IDS[i]) .. ";wait 0.4;/ma 'Utsusemi: Ichi' <me>")
            log.info("Utsusemi: Ichi => Cancel Shadows => Utsusemi: Ichi")
            break
        end
    end
    if not cancelled then
        windower.send_command("input /ma 'Utsusemi: Ichi' <me>")
        log.info("Utsusemi: Ichi")
    end
end

function common_job.auto_utsusemi()
    local recasts     = windower.ffxi.get_spell_recasts() or {}
    local ni_recast   = (utsu_ni_id and recasts[utsu_ni_id]) or 9999
    local ichi_recast = (utsu_ichi_id and recasts[utsu_ichi_id]) or 9999

    local shadows     = 0
    for i, name in ipairs(COPY_IMAGE_NAMES) do
        if buffactive[name] then
            shadows = i
            break
        end
    end

    if shadows >= 3 then
        log.info("3+ Shadows, Utsusemi Skipped.")
        return
    end

    if ni_recast == 0 then
        windower.send_command("input /ma 'Utsusemi: Ni' <me>")
        log.info("Utsusemi: Ni")
        return
    end

    if ichi_recast == 0 then
        utsusemi_ichi_cancel_shadow()
        return
    end
end

function common_job.auto_recast_downgrade(spell)
    if spell.action_type == "Magic" then
        local recast = codex.get_spell_recast(spell.english)
        if recast > 0 then
            local downgrade_spell = codex.get_spell_downgrade(spell.english)
            if downgrade_spell then
                cancel_spell()
                windower.send_command(("input /ma %s %s"):format(downgrade_spell, spell.target.raw))
                log.info(("%s [%s] => %s"):format(spell.english, utils.pretty_time(recast), downgrade_spell))
                return true
            end
        end
    end
end

function common_job.auto_cure_downgrade(spell)
    if _auto_downgrade_cure_mode.current ~= "on" then return end

    -- Only care about magic cures
    if not spell then
        return false
    end

    local base = codex.get_base(spell.english)
    if base ~= "Cure" and base ~= "Curaga" then
        return false
    end

    -- We'll need this when we send the replacement spell
    local raw_target = (spell.target and spell.target.raw) or "<t>"

    -----------------------------------------------------------------------
    -- Determine missing HP:
    --   Cure   → based on the spell's actual target's missing HP
    --   Curaga → based on the most injured party member's missing HP
    -----------------------------------------------------------------------
    local missing

    local party = windower.ffxi.get_party()
    local target_name = spell.target and spell.target.name
    if not target_name then
        local target = windower.ffxi.get_mob_by_target(spell.target.raw)
        target_name = target and target.name
    end

    if base == "Cure" and not buffactive["Accession"] then
        local mob

        -- Case 1: self-target (</me>): use player vitals
        local player = windower.ffxi.get_player()
        if player and target_name == player.name then
            local vit = player.vitals or player
            if vit and vit.hp and vit.hpp then
                mob = {
                    name = player.name,
                    hp   = vit.hp,
                    hpp  = vit.hpp,
                }
            end
        else
            for i = 0, 17 do
                local member = party["p" .. i]
                if member and member.name == target_name then
                    if member.hp and member.hpp then
                        mob = {
                            name = member.name,
                            hp   = member.hp,
                            hpp  = member.hpp,
                        }
                        break
                    end
                end
            end
        end

        if not mob or not mob.hp or not mob.hpp then
            return false
        end

        local hp  = mob.hp
        local hpp = mob.hpp

        -- Dead, unknown, or nonsense → don't interfere
        if hp <= 0 or hpp <= 0 or hpp > 100 then
            return false
        end

        local max_hp = math.floor(hp * 100 / hpp + 0.5)
        missing = max_hp - hp
    elseif base == "Curaga" or (base == "Cure" and buffactive["Accession"]) then
        -- Look across the main party (p0–p5) and find the member
        -- with the largest absolute HP missing. Curaga only affects
        -- your party, not the whole alliance.
        local party = windower.ffxi.get_party()
        if not party then
            return false
        end

        local worst_missing = 0

        for i = 0, 5 do
            local member = party["p" .. i]
            if member and member.hp and member.hpp then
                local mhp  = member.hp
                local mhpp = member.hpp
                if mhp > 0 and mhpp > 0 and mhpp <= 100 then
                    local mmax  = math.floor(mhp * 100 / mhpp + 0.5)
                    local mdiff = mmax - mhp
                    if mdiff > worst_missing then
                        worst_missing = mdiff
                    end
                end
            end
        end

        missing = worst_missing
    end

    -- If we still couldn't compute missing HP, bail out.
    if not missing then
        return false
    end

    -----------------------------------------------------------------------
    -- Nothing to heal:
    --   If you tried to cast a higher tier (e.g. Cure IV) and nobody
    --   actually needs HP (or very little), downgrade to the base spell.
    --   If you already cast the base spell, just let it through.
    -----------------------------------------------------------------------
    if missing <= 0 then
        if spell.english ~= base then
            cancel_spell()
            windower.send_command(
                ('input /ma "%s" %s'):format(base, raw_target)
            )
            log.info(("%s => %s"):format(spell.english, base))
            return true
        else
            return false
        end
    end

    -----------------------------------------------------------------------
    -- Tier lists and rough missing-HP thresholds.
    -- Thresholds are "step up to the next tier if missing HP > threshold".
    -----------------------------------------------------------------------
    local TIER_LISTS = {
        Cure = {
            "Cure",
            "Cure II",
            "Cure III",
            "Cure IV",
            "Cure V",
            "Cure VI",
        },
        Curaga = {
            "Curaga",
            "Curaga II",
            "Curaga III",
            "Curaga IV",
            "Curaga V",
        },
    }

    -- These are intentionally simple, approximate bands.
    -- missing <= 150  → tier 1
    -- missing <= 350  → tier 2
    -- missing <= 650  → tier 3
    -- missing <= 1000 → tier 4
    -- missing <= 1400 → tier 5
    -- > last threshold → highest tier
    local THRESHOLDS = {
        Cure   = { 150, 350, 650, 1000, 1400 },
        Curaga = { 200, 450, 800, 1200, 1600 },
    }
    local DIVINE_SEAL_THRESHOLDS = {
        Cure   = { 350, 650, 1000, 1400, 1800 },
        Curaga = { 450, 800, 1200, 1600, 2000 },
    }

    local tiers      = TIER_LISTS[base]
    local thresholds = THRESHOLDS[base]
    if buffactive["Divine Seal"] then
        thresholds = DIVINE_SEAL_THRESHOLDS[base]
    end

    if not tiers or not thresholds then
        return false
    end

    -- Figure out which tier the player actually tried to cast
    local original_index
    for i, name in ipairs(tiers) do
        if name == spell.english then
            original_index = i
            break
        end
    end
    -- If we somehow don't recognize it, don't meddle.
    if not original_index then
        return false
    end

    -----------------------------------------------------------------------
    -- Compute the "ideal" tier index from missing HP
    -----------------------------------------------------------------------
    local ideal_index = 1
    for i, thr in ipairs(thresholds) do
        if missing > thr then
            ideal_index = i + 1
        else
            break
        end
    end
    if ideal_index > #tiers then
        ideal_index = #tiers
    end

    -- Never *upgrade* beyond what the user asked for; only downgrade.
    if ideal_index > original_index then
        ideal_index = original_index
    end

    -----------------------------------------------------------------------
    -- Filter to tiers we can actually cast, up to original_index.
    -----------------------------------------------------------------------
    local castable = {}
    for i = 1, original_index do
        local name = tiers[i]
        local can, _, _ = codex.player_can_cast(name)
        if can then
            castable[i] = true
        end
    end

    -- Walk downward from the ideal tier until we find a castable one.
    local chosen_index
    for i = ideal_index, 1, -1 do
        if castable[i] then
            chosen_index = i
            break
        end
    end

    -- If nothing valid, bail out and let the original spell go.
    if not chosen_index then
        return false
    end

    local chosen_spell = tiers[chosen_index]

    -- If we already picked the same spell, no need to do anything.
    if chosen_spell == spell.english then
        return false
    end

    cancel_spell()
    windower.send_command(
        ('input /ma "%s" %s'):format(chosen_spell, raw_target)
    )
    log.info(("%s => %s"):format(spell.english, chosen_spell))
    return true
end

function common_job.auto_debuff_removal()
    -- Decide whether to cast Erase or a -na spell on the current target (<t>).
    -- Returns true if it issued a spell command, false/nil otherwise.

    local target = windower.ffxi.get_mob_by_target('t')
    if not target or not target.name then
        return false
    end

    local buff_ids
    if type(partybuffs) == "table" and partybuffs[target.name] and partybuffs[target.name].buffs then
        buff_ids = partybuffs[target.name].buffs
    else
        local me = windower.ffxi.get_player()
        if me and me.name == target.name and me.buffs then
            buff_ids = me.buffs
        end
    end

    if not buff_ids or next(buff_ids) == nil then
        -- local can, _, _ = codex.player_can_cast("Erase")
        -- if can and codex.get_spell_recast("Erase") == 0 then
        --     windower.send_command('input /ma "Erase" <t>')
        --     log.info(("Erase"))
        --     return true
        -- end
        return false
    end

    -- Priority of which debuff to clear first when multiple exist.
    local REMOVAL_PRIORITY = {
        "Doom",
        "Curse II",
        "Curse",
        "Amnesia",
        "Petrification",
        "Paralysis",
        "Silence",
        "Disease",
        "Plague",
        "Blindness",
        "Poison",
    }

    local removal_candidates = {} -- [buff_name] = removal_spell
    local has_erase_candidate = false

    for _, buff_id in ipairs(buff_ids) do
        local b = res.buffs[buff_id]
        local name = (b.en or b.english or b.name)
        if name then
            local removal_spell = codex.DEBUFF_REMOVAL_MAP[name]
            if removal_spell then
                removal_candidates[name] = removal_spell
            else
                -- Debuff we don't have a -na for → likely Erase/erasable.
                has_erase_candidate = true
            end
        end
    end

    -- If no debuffs at all, do nothing.
    if not has_erase_candidate and next(removal_candidates) == nil then
        return false
    end

    local function can_cast_now(spell_name)
        local can, _, _ = codex.player_can_cast(spell_name)
        if not can then return false end
        local rec = codex.get_spell_recast(spell_name)
        return (not rec) or rec == 0
    end

    -----------------------------------------------------------------------
    -- Decide: Erase vs -na
    --  - If there is ANY debuff that looks Erase-able AND Erase is ready,
    --    we prefer Erase.
    --  - Otherwise, pick the highest-priority -na spell that is ready.
    --  - If no -na is ready but we *do* have an Erase candidate and Erase
    --    is ready, fall back to Erase.
    -----------------------------------------------------------------------
    local chosen_spell

    if false and has_erase_candidate and can_cast_now("Erase") then
        chosen_spell = "Erase"
    else
        -- Try prioritized -na spells first.
        for _, status_name in ipairs(REMOVAL_PRIORITY) do
            local removal_spell = removal_candidates[status_name]
            if removal_spell and can_cast_now(removal_spell) then
                chosen_spell = removal_spell
                break
            end
        end

        -- If none of the prioritized ones are ready, fall back to any candidate.
        if not chosen_spell then
            for _, removal_spell in pairs(removal_candidates) do
                if can_cast_now(removal_spell) then
                    chosen_spell = removal_spell
                    break
                end
            end
        end

        -- If still nothing but we have an Erase candidate and Erase is ready, use Erase.
        if not chosen_spell and has_erase_candidate and can_cast_now("Erase") then
            chosen_spell = "Erase"
        end
    end

    if not chosen_spell then
        return false
    end

    windower.send_command(("input /ma \"%s\" <t>"):format(chosen_spell))
    log.info(("%s"):format(chosen_spell))
    return true
end

function common_job.auto_echo_drops(spell)
    if spell.action_type == "Magic" and (buffactive["Silence"] or buffactive["silence"]) then
        cancel_spell()
        windower.send_command("input /item \"Echo Drops\" <me>;wait 1.2;input /ma \"" ..
            spell.english .. "\" " .. spell.target.raw)
        log.info(("%s (Silenced) => Echo Drops => %s"):format(spell.english, spell.english))
        return true
    end
end

function common_job.auto_remedy(spell)
    if buffactive["Paralyze"] or buffactive["paralyze"] then
        cancel_spell()
        if spell.action_type == "Magic" then
            windower.send_command("input /item \"Remedy\" <me>;wait 1.2;input /ma \"" ..
                spell.english .. "\" " .. spell.target.raw)
        elseif spell.action_type == "Ability" then --TODO: Is 'Ability' right here?
            windower.send_command("input /item \"Remedy\" <me>;wait 1.2;input /ja \"" ..
                spell.english .. "\" " .. spell.target.raw)
        end

        log.info(("%s (Paralyzed) => Remedy => %s"):format(spell.english, spell.english))
        return true
    end
end

function common_job.ja_then_recast(ja_name, spell, delay)
    cancel_spell()
    if not delay then delay = 1.2 end
    windower.send_command(("input /ja \"%s\" <me>;wait %s;input /ma \"%s\" %s"):format(ja_name, delay, spell.english,
        spell.target.raw))
    log.info(("%s => %s => %s"):format(spell.english, ja_name, spell.english))
end

function common_job.handle_strategem(cmd)
    cmd = cmd:lower()

    if cmd == "light" then
        if buffactive["Light Arts"] then
            windower.send_command("input /recast \"Addendum: White\";input /ja \"Addendum: White\" <stpc>")
        else
            windower.send_command("input /recast \"Light Arts\";input /ja \"Light Arts\" <stpc>")
        end
        return
    elseif cmd == "dark" then
        if buffactive["Dark Arts"] then
            windower.send_command("input /recast \"Addendum: Black\";input /ja \"Addendum: Black\" <stpc>")
        else
            windower.send_command("input /recast \"Dark Arts\";input /ja \"Dark Arts\" <stpc>")
        end
        return
    end

    local light_arts_active = buffactive["Light Arts"] or buffactive["Addendum: White"]
    local dark_arts_active = buffactive["Dark Arts"] or buffactive["Addendum: Black"]
    if not light_arts_active and not dark_arts_active then return end

    if cmd == "speed" then
        if light_arts_active then
            windower.send_command("input /recast Celerity;input /ja Celerity <stpc>")
            return
        elseif dark_arts_active then
            windower.send_command("input /recast Alacrity;input /ja Alacrity <stpc>")
            return
        end
    elseif cmd == "cost" then
        if light_arts_active then
            windower.send_command("input /recast Penury;input /ja Penury <stpc>")
            return
        elseif dark_arts_active then
            windower.send_command("input /recast Parsimony;input /ja Parsimony <stpc>")
            return
        end
    elseif cmd == "aoe" then
        if light_arts_active then
            windower.send_command("input /recast Accession;input /ja Accession <stpc>")
            return
        elseif dark_arts_active then
            windower.send_command("input /recast Manifestation;input /ja Manifestation <stpc>")
            return
        end
    elseif cmd == "potency" then
        if light_arts_active then
            windower.send_command("input /recast Rapture;input /ja Rapture <stpc>")
            return
        elseif dark_arts_active then
            windower.send_command("input /recast Ebullience;input /ja Ebullience <stpc>")
            return
        end
    end
end

local function handle_element_cast(cmd)
    local a1, tail = cmd:match("^(%S+)%s*(.*)$")
    a1 = (a1 or ""):lower()
    local a2 = (tail ~= "" and tail) or nil

    local current_element = _element_mode.current
    local element_map = codex.ELEMENT_SPELLS[current_element]
    if element_map then
        local action_map = element_map[a1]
        if action_map then
            if a1 == "qd" and #action_map == 1 then
                local shot = action_map[1]
                windower.send_command(("input /recast \"%s\";input /ja \"%s\" <stnpc>"):format(shot, shot))
                return
            end
            if a1 == "maneuver" and #action_map == 1 then
                local maneuver = action_map[1]
                windower.send_command(("input /recast \"%s\";input /target <me>;input /ja \"%s\" <stpc>"):format(maneuver, maneuver))
                return
            end

            local start_index
            if a2 then
                local n = tonumber(a2)
                if n and n >= 1 and n <= #action_map then
                    start_index = n
                else
                    start_index = #action_map
                end
            else
                start_index = #action_map
            end

            if not start_index then return end

            local chosen_spell = action_map[start_index]

            for idx = start_index, 1, -1 do
                local spell = action_map[idx]
                if spell and codex.player_can_cast(spell) then
                    chosen_spell = spell
                    break
                end
            end

            if chosen_spell then
                local target = "<stnpc>"
                if a1 == "buff" or a1 == "en" or a1 == "bar" or a1 == "bara" or a1 == "storm" or a1 == "spirit" then
                    target = "<stpc>"
                end
                windower.send_command(("input /recast \"%s\";input /ma \"%s\" %s"):format(chosen_spell, chosen_spell,
                    target))
            end
        end
    end
end

local function handle_status_cast(cmd)
    local a1, tail = cmd:match("^(%S+)%s*(.*)$")
    a1 = (a1 or ""):lower()
    local a2 = (tail ~= "" and tail) or nil

    local current_status = _status_mode.current

    local status_map = codex.STATUS_SPELLS[current_status]
    if status_map then
        local action_map = status_map[a1]
        if action_map then
            local start_index
            if a2 then
                local n = tonumber(a2)
                if n and n >= 1 and n <= #action_map then
                    start_index = n
                else
                    start_index = #action_map
                end
            else
                start_index = #action_map
            end

            if not start_index then return end

            local chosen_spell = action_map[start_index]

            for idx = start_index, 1, -1 do
                local spell = action_map[idx]
                if spell and codex.player_can_cast(spell) then
                    chosen_spell = spell
                    break
                end
            end

            if chosen_spell then
                local target = "<stnpc>"
                if a1 == "bar" or a1 == "bara" or a1 == "rm" then
                    target = "<stpc>"
                end
                windower.send_command(("input /recast %s;input /ma %s %s"):format(chosen_spell, chosen_spell, target))
            end
        end
    end
end

function common_job.handle_cast(cmd)
    local a1, tail = cmd:match("^(%S+)%s*(.*)$")
    a1 = (a1 or ""):lower()
    local a2 = (tail ~= "" and tail) or nil

    if a1 == "element" then
        handle_element_cast(a2)
    elseif a1 == "status" then
        handle_status_cast(a2)
    end
end

function common_job.init_element(value)
    _element_mode:set(value)
end

function common_job.handle_element_mode(cmd)
    if not cmd then return false end

    cmd = cmd:lower()

    if cmd == "cycle" then
        _element_mode:cycle()
        utils.echo("Element: " .. utils.capitalize_words(_element_mode.current))
        return true
    elseif cmd == "cycle back" or cmd == "cycleback" then
        _element_mode:cycleback()
        utils.echo("Element: " .. utils.capitalize_words(_element_mode.current))
        return true
    else
        _element_mode:set(cmd)
        utils.echo("Element: " .. utils.capitalize_words(_element_mode.current))
        return true
    end
end

function common_job.handle_status_mode(cmd)
    if not cmd then return false end

    cmd = cmd:lower()

    if cmd == "cycle" then
        _status_mode:cycle()
        utils.echo("Status: " .. utils.capitalize_words(_status_mode.current))
        return true
    elseif cmd == "cycle back" or cmd == "cycleback" then
        _status_mode:cycleback()
        utils.echo("Status: " .. utils.capitalize_words(_status_mode.current))
        return true
    else
        _status_mode:set(cmd)
        utils.echo("Status: " .. utils.capitalize_words(_status_mode.current))
        return true
    end
end

function common_job.toggle_auto_downgrade_cure()
    _auto_downgrade_cure_mode:cycle()
    utils.echo("Cure Optimization: " .. utils.pretty_mode_value(_auto_downgrade_cure_mode.current))
end

return common_job
