-- Path of Building
--
-- Module: Calc Rotation
-- Calculates a chain of skill uses. Every use is an ordinary calculation with its own parameters;
-- this module only decides the parameters, places the uses in time and adds up the results.
-- A use has a list of damage events, which can go on after the use itself:
--   { kind = "hit", time, count, result }              count hits that land at one moment
--   { kind = "bleed", "poison" or "ignite", start, finish, count, result }   damage over time from count applications
--

---@class Calcs
local calcs = require("Modules.CalcBase")

local pairs = pairs
local ipairs = ipairs
local t_insert = table.insert
local t_sort = table.sort
local t_concat = table.concat
local m_min = math.min
local m_max = math.max
local m_ceil = math.ceil
local s_format = string.format
local m_huge = math.huge

local EPSILON = 1e-9
local MAX_LOOPS = 200
-- Ailments that deal damage, with the Config option for their number on the enemy
local AILMENTS = {
	{ kind = "bleed", name = "Bleed", option = "multiplierBleedsOnEnemy" },
	{ kind = "poison", name = "Poison", option = "multiplierPoisonOnEnemy" },
	{ kind = "ignite", name = "Ignite", option = "multiplierIgniteOnEnemy" },
}

---@class RotationUse
---@field group number index of the socket group
---@field skill number? index of the skill in the group (default: the group's main skill)
---@field weaponSet number
---@field part number? stat set of the skill (default: the one chosen on the gem)
---@field config table<string, any>? Config options; false clears an option
---@field modifiers string? custom modifier lines
---@field groups table<number, boolean>? socket groups to enable or disable

---@class RotationEffect
---@field name string
---@field duration number? seconds; without it the effect lasts until a step removes it
---@field keepUp boolean? active from the start and never runs out
---@field config table<string, any>?
---@field modifiers string?
---@field groups number[]? socket groups that are only enabled while the effect is active
---@field extraHits number? hits added to each use, entered by the player
---@field extraHitDamage number? damage of the extra hits, as a percentage of the skill's own hit (default: 100)
---@field onEnemy boolean? counts for hits that land while it is active (default: for uses that start while it is active)

---@class RotationCounter
---@field name string
---@field maximum number
---@field start number?
---@field lifeCostPercent number? gained per use, as a percentage of its life cost
---@field perUse table<number, number>? gained per use of a socket group's skill

---@class RotationStep
---@field name string? for a step without a skill
---@field group number? without it the step only applies and removes effects
---@field skill number?
---@field weaponSet number?
---@field parts number[]?
---@field uses number?
---@field holdTime number?
---@field needs table<string, number>? counter values; the use empties these counters
---@field ifNotReady "skip"|"wait"|nil
---@field otherwise RotationStep? used instead when the step is not ready
---@field applies string[]?
---@field removes string[]?

---@class Rotation
---@field name string
---@field start RotationStep[]? run once
---@field steps RotationStep[]
---@field effects RotationEffect[]?
---@field counters RotationCounter[]?
---@field swapTime number?
---@field fightLength number?

local function checkModifiers(text)
	for line in text:gmatch("[^\n]+") do
		local mods, extra = modLib.parseMod(line)
		if not mods or extra then
			return "Modifier not recognised: " .. line
		end
	end
end

local function checkUse(build, use)
	local group = build.skillsTab.socketGroupList[use.group]
	if group and not group.enabled then
		return "Skill group is disabled"
	end
	local activeSkill = group and group.displaySkillList and group.displaySkillList[use.skill or group.mainActiveSkill or 1]
	if not activeSkill then
		return "Skill not found"
	elseif group["set" .. use.weaponSet] == false then
		return "Not usable with weapon set " .. use.weaponSet
	elseif use.part and not activeSkill.activeEffect.grantedEffect.statSets[use.part] then
		return "Skill part not found"
	end
	return use.modifiers and checkModifiers(use.modifiers)
end

-- Calculates one skill use on the build with its own parameters, and restores the build
---@param build Build
---@param use RotationUse
---@return table output
---@return Env env
function calcs.calcRotationUse(build, use)
	local message = checkUse(build, use)
	if message then
		error(message, 0)
	end
	local group = build.skillsTab.socketGroupList[use.group]
	local activeEffect = group.displaySkillList[use.skill or group.mainActiveSkill or 1].activeEffect
	local configTab = build.configTab
	local configSet = configTab.configSets[configTab.activeConfigSetId]
	local restore = { }
	local function set(tbl, key, value)
		local old = tbl[key]
		t_insert(restore, function() tbl[key] = old end)
		tbl[key] = value
	end

	set(build, "buildFlag", build.buildFlag)
	set(configTab, "modList", configTab.modList)
	set(configTab, "enemyModList", configTab.enemyModList)
	set(configTab, "enemyLevel", configTab.enemyLevel)
	-- Some options change the input or the placeholders while they are applied, so both are copies
	local input = copyTable(configSet.input, true)
	for name, value in pairs(use.config or { }) do
		input[name] = value or nil
	end
	set(configSet, "input", input)
	set(configTab, "input", input)
	set(configSet, "placeholder", copyTable(configSet.placeholder, true))
	set(configTab, "placeholder", configSet.placeholder)
	if use.modifiers then
		local customModsList = copyTable(configSet.customModsList or { }, true)
		t_insert(customModsList, { title = "Rotation", enabled = true, text = use.modifiers })
		set(configSet, "customModsList", customModsList)
	end
	for index, enabled in pairs(use.groups or { }) do
		set(build.skillsTab.socketGroupList[index], "enabled", enabled)
	end
	set(group, "enabled", true)
	set(group, "mainActiveSkill", use.skill or group.mainActiveSkill)
	if use.part then
		local statSet = copyTable(activeEffect.srcInstance.statSet or { }, true)
		statSet[activeEffect.grantedEffect.id] = use.part
		set(activeEffect.srcInstance, "statSet", statSet)
	end

	local ok, output, env = pcall(function()
		configTab:BuildModList()
		local env = calcs.initEnv(build, "CALCULATOR", { mainSocketGroup = use.group, weaponSet = use.weaponSet })
		-- The rotation keeps track of cooldowns itself and needs the time of the use alone
		env.modDB:NewMod("CooldownDoesNotLimitSkillSpeed", "FLAG", true, "Rotation")
		env.triggerSourceCache = { }
		calcs.perform(env, true)
		return env.player.output, env
	end)
	for i = #restore, 1, -1 do
		restore[i]()
	end
	if not ok then
		error(output, 0)
	end
	return output, env
end

-- Number of separate hits of one use that TotalDPS spreads over time with HitSpeed
local function getHitsPerUse(output, env)
	if not output.HitSpeed then
		return 1
	end
	local hits = output.AverageBurstHits or 1
	local mainSkill = env.player.mainSkill
	if mainSkill.activeEffect.statSet.skillFlags.bothWeaponAttack and mainSkill.skillData.doubleHitsWhenDualWielding then
		-- Already part of DpsMultiplier
		hits = hits / 2
	end
	return hits
end

-- The ailments that one use inflicts, by kind:
--   count, duration, limit   applications per use, seconds, how many can deal damage at once
--   strongestOnly            of several skills only the strongest one deals damage
--   fixedDPS, singleDPS      DPS of all or of one application, where PoB ignores the number on the enemy
--   chance                   chance for one hit to inflict it
--   critShare, range         share of the applications that come from crits, and the damage they roll
local function getAilments(output, hitsPerUse)
	local ailments = { }
	for _, info in ipairs(AILMENTS) do
		local name = info.name
		local chance, passes = 0, 0
		local critShare, range, highestDPS = 0, nil, 0
		for _, pass in ipairs({ output, output.MainHand or { }, output.OffHand or { } }) do
			if pass[name .. "ChanceOnHit"] then
				-- PoB's own PoisonChance and IgniteChance rise with the number on the enemy
				local critChance = (pass.CritChance or 0) / 100
				local passChance = pass[name .. "ChanceOnHit"] * (1 - critChance) + pass[name .. "ChanceOnCrit"] * critChance
				chance = chance + passChance
				passes = passes + 1
				if passChance > 0 and pass[name .. "SourceRange"] and (pass[name .. "DPS"] or 0) > highestDPS then
					critShare = pass[name .. "ChanceOnCrit"] * critChance / passChance
					range, highestDPS = pass[name .. "SourceRange"], pass[name .. "DPS"]
				end
			end
		end
		if info.kind == "bleed" then
			chance, passes = output.BleedChance or 0, 1
		end
		if chance > 0 and output[name .. "DPS"] and output[name .. "Duration"] then
			local ailment = {
				count = (output.HitChance or 100) / 100 * chance / passes / 100 * (output.DpsMultiplier or 1) * hitsPerUse,
				duration = output[name .. "Duration"],
				limit = output[name .. "StacksMax"] or 1,
				strongestOnly = info.kind == "bleed",
				chance = m_min((output.HitChance or 100) / 100 * chance / passes / 100, 1),
				critShare = critShare,
				range = range,
				dps = { },
			}
			if info.kind == "poison" and output.GasCloudPoison then
				-- One poison while the enemy is inside the cloud
				ailment.count, ailment.duration = 1, output.Duration or ailment.duration
				ailment.strongestOnly, ailment.fixedDPS = true, output.PoisonDPS
			elseif info.kind == "poison" and output.NecroticPoison then
				ailment.singleDPS = output.PoisonUnmitigatedDamage * (output.PoisonEffMult or 1) / ailment.duration
			end
			ailments[info.kind] = ailment.count > 0 and ailment.duration > 0 and ailment or nil
		end
	end
	return ailments
end

-- Average of the strongest ailment that a number of hits leave behind, relative to the damage range of the skill.
-- Every hit has its own chance, damage roll and crit
---@param ailment table
---@param hitGroups table[] count and damage of the hits
---@return number
local function getStrongestApplication(ailment, hitGroups)
	local range, critShare = ailment.range, ailment.critShare
	local function getChanceBelow(damage, low, high)
		return damage >= high and 1 or damage <= low and 0 or (damage - low) / (high - low)
	end
	local highest = m_max(range.hitMax, range.critMax)
	local steps, sum = 2000, 0
	for i = 1, steps do
		local damage = (i - 0.5) / steps * highest
		local allBelow = 1
		for _, group in ipairs(hitGroups) do
			if group.damage > 0 then
				local ownDamage = damage / group.damage
				local below = (1 - critShare) * getChanceBelow(ownDamage, range.hitMin, range.hitMax) + critShare * getChanceBelow(ownDamage, range.critMin, range.critMax)
				allBelow = allBelow * (1 - ailment.chance * (1 - below)) ^ group.count
			end
		end
		sum = sum + 1 - allBelow
	end
	return sum / steps
end

-- PoB calculates ailments for equal hits. With extra hits that deal another percentage of the damage, this gives
-- the number of ailments to calculate and the factor for their DPS. The chance to inflict stays the same
---@param useResult table
---@param ailment table
---@param count number
---@return number count
---@return number factor
local function getUnequalHits(useResult, ailment, count)
	local mixed, equal = { }, { }
	for _, group in ipairs(useResult.hitGroups) do
		local groupCount = count * group.count / useResult.hits
		t_insert(mixed, { count = groupCount, damage = group.damage })
		t_insert(equal, { count = groupCount / ailment.chance, damage = 1 })
	end
	if ailment.limit <= 1 then
		if not ailment.range then
			return count, 1
		end
		local strongest = getStrongestApplication(ailment, equal)
		for index, group in ipairs(mixed) do
			equal[index].damage = group.damage
		end
		return count, strongest > 0 and getStrongestApplication(ailment, equal) / strongest or 1
	end
	-- The strongest ones fill the limit first
	t_sort(mixed, function(a, b) return a.damage > b.damage end)
	local room, counted = ailment.limit, 0
	for _, group in ipairs(mixed) do
		local active = m_min(group.count, room)
		room = room - active
		counted = counted + active * group.damage
	end
	-- Below one PoB does not see the enemy as poisoned or ignited
	local calculated = m_max(count * useResult.hitDamage / useResult.hits, m_min(count, 1))
	return calculated, counted / m_min(calculated, ailment.limit)
end

-- PoB's own DPS for damage of a skill that the rotation does not count
local function getUncountedDamage(output, env, ailments)
	return {
		Poison = not ailments.poison and output.PoisonDPS or 0,
		Ignite = not ailments.ignite and output.IgniteDPS or 0,
		["Damage over time"] = m_max(output.TotalDot or 0, output.TotalDotInstance or 0),
		Decay = output.DecayDPS or 0,
		Impale = output.ImpaleDPS or 0,
		Minions = env.minion and env.minion.output.CombinedDPS or 0,
	}
end

-- Turns the active effects into parameters. Effects of the rotation that are not active are switched off
local function addEffectParameters(rotation, use, active)
	local lines = { }
	use.config, use.groups = { }, { }
	for _, effect in ipairs(rotation.effects or { }) do
		for name in pairs(effect.config or { }) do
			use.config[name] = false
		end
		for _, index in ipairs(effect.groups or { }) do
			use.groups[index] = false
		end
	end
	for _, effect in ipairs(rotation.effects or { }) do
		if active[effect.name] then
			for name, value in pairs(effect.config or { }) do
				use.config[name] = value
			end
			for _, index in ipairs(effect.groups or { }) do
				use.groups[index] = true
			end
			if effect.modifiers then
				t_insert(lines, effect.modifiers)
			end
		end
	end
	use.modifiers = lines[1] and t_concat(lines, "\n")
end

-- The hits of one skill part in a use, before it is known what they deal
---@param use table
---@return table[] events
function calcs.getRotationHits(use)
	return { { kind = "hit", time = use.finish } }
end

local function getWeaponSet(build, step)
	return step.weaponSet or build.skillsTab:GetSocketGroupWeaponSet(build.skillsTab.socketGroupList[step.group])
end

local function validate(build, rotation)
	local errors = { }
	local effects, counters = { }, { }
	for _, effect in ipairs(rotation.effects or { }) do
		effects[effect.name] = true
		local message = effect.modifiers and checkModifiers(effect.modifiers)
		for _, index in ipairs(effect.groups or { }) do
			if not build.skillsTab.socketGroupList[index] then
				message = message or "Skill not found"
			end
		end
		if message then
			t_insert(errors, { effect = effect, message = message })
		end
	end
	for _, counter in ipairs(rotation.counters or { }) do
		counters[counter.name] = counter
	end
	local function checkStep(step)
		local message
		if step.group then
			if not build.skillsTab.socketGroupList[step.group] then
				message = "Skill not found"
			else
				for _, part in ipairs(step.parts or { false }) do
					message = message or checkUse(build, { group = step.group, skill = step.skill, weaponSet = getWeaponSet(build, step), part = part or nil })
				end
			end
		end
		for _, list in ipairs({ step.applies or { }, step.removes or { } }) do
			for _, name in ipairs(list) do
				if not effects[name] then
					message = message or "Effect not found: " .. name
				end
			end
		end
		for name, value in pairs(step.needs or { }) do
			if not counters[name] then
				message = message or "Counter not found: " .. name
			elseif value > counters[name].maximum then
				message = message or s_format("%s cannot reach %g", name, value)
			elseif step.ifNotReady == "wait" and not step.otherwise then
				message = message or s_format("Waiting does not fill %s", name)
			end
		end
		if message then
			t_insert(errors, { step = step, message = message })
		end
		if step.otherwise then
			checkStep(step.otherwise)
		end
	end
	for _, step in ipairs(rotation.start or { }) do
		checkStep(step)
	end
	for _, step in ipairs(rotation.steps) do
		checkStep(step)
	end
	if not rotation.steps[1] then
		t_insert(errors, { message = "The rotation has no steps" })
	end
	return errors
end

-- Walks through the rotation until isDone(timeline) at the start of a loop
local function runTimeline(build, rotation, calculate, isDone)
	local effectByName = { }
	local timeline = { time = 0, uses = { }, skipped = { }, loops = 0, effects = { } }
	local shownEffects = { }
	local effectEnd, cooldownEnd, counterValue = { }, { }, { }
	local bleedEnd = 0
	local flying = { } -- hits that have not landed yet
	local weaponSet
	for _, effect in ipairs(rotation.effects or { }) do
		effectByName[effect.name] = effect
		if effect.keepUp then
			effectEnd[effect.name] = m_huge
			t_insert(timeline.effects, { name = effect.name, start = 0, finish = m_huge })
		end
	end
	for _, counter in ipairs(rotation.counters or { }) do
		counterValue[counter.name] = counter.start or 0
	end

	local function cooldownKey(step)
		return "cooldown" .. step.group .. "." .. tostring(step.skill)
	end

	-- Effects on you count from the start of the use, effects on the enemy when the hit lands
	local function setActiveEffects(target, moment, started)
		target.active, target.effects = { }, { }
		-- hitDamage is the damage of all hits together, in hits of the skill itself
		target.hits, target.hitDamage, target.hitGroups = 1, 1, { { count = 1, damage = 1 } }
		for _, effect in ipairs(rotation.effects or { }) do
			local isActive = (effectEnd[effect.name] or 0) > moment + EPSILON
			if started and not effect.onEnemy then
				isActive = started[effect.name]
			end
			if isActive then
				target.active[effect.name] = true
				t_insert(target.effects, effect.name)
				if effect.extraHits then
					local damage = (effect.extraHitDamage or 100) / 100
					target.hits = target.hits + effect.extraHits
					target.hitDamage = target.hitDamage + effect.extraHits * damage
					t_insert(target.hitGroups, { count = effect.extraHits, damage = damage })
				end
			end
		end
	end

	-- Lands every hit up to a moment, with the state of the enemy at that time
	local function landHits(moment)
		while true do
			local time = m_huge
			for _, event in ipairs(flying) do
				time = m_min(time, event.time)
			end
			if time > moment + EPSILON then
				return
			end
			local later = { }
			for _, event in ipairs(flying) do
				if event.time > time + EPSILON then
					t_insert(later, event)
				else
					local use = event.use
					setActiveEffects(use, event.time, use.active)
					local result = calculate(use.step, use.weaponSet, use.step.parts and use.step.parts[event.part], use.active, use.bleeding)
					event.result, event.count, event.hitDamage = result, use.hits, use.hitDamage
					-- The same for every use with this result, because both depend on the active effects
					result.hits, result.hitDamage, result.hitGroups = use.hits, use.hitDamage, use.hitGroups
					use.parts[event.part] = result
					for _, info in ipairs(AILMENTS) do
						local ailment = result.ailments[info.kind]
						if ailment then
							t_insert(use.events, { kind = info.kind, use = use, result = result, start = event.time, finish = event.time + ailment.duration, count = ailment.count * event.count })
							if info.kind == "bleed" then
								bleedEnd = m_max(bleedEnd, event.time + ailment.duration)
							end
						end
					end
				end
			end
			flying = later
		end
	end

	local function getState()
		local state = { "set" .. tostring(weaponSet), s_format("bleed%.6f", m_max(bleedEnd - timeline.time, 0)) }
		for _, list in ipairs({ effectEnd, cooldownEnd }) do
			for name, finish in pairs(list) do
				if finish > timeline.time + EPSILON then
					t_insert(state, s_format("%s=%.6f", name, finish - timeline.time))
				end
			end
		end
		for name, value in pairs(counterValue) do
			t_insert(state, s_format("%s=%.6f", name, value))
		end
		for _, event in ipairs(flying) do
			t_insert(state, s_format("hit%s.%d.%s=%.6f", cooldownKey(event.use.step), event.part, t_concat(event.use.effects, ","), event.time - timeline.time))
		end
		t_sort(state)
		return t_concat(state, "|")
	end

	local function useStep(step, isStart)
		local readyAt = step.group and cooldownEnd[cooldownKey(step)] or 0
		local hasCounters = true
		for name, value in pairs(step.needs or { }) do
			hasCounters = hasCounters and counterValue[name] >= value - EPSILON
		end
		local waited = 0
		if not hasCounters or readyAt > timeline.time + EPSILON then
			if step.otherwise then
				return useStep(step.otherwise, isStart)
			elseif step.ifNotReady == "wait" then
				waited = readyAt - timeline.time
				timeline.time = readyAt
			else
				timeline.skipped[step] = (timeline.skipped[step] or 0) + 1
				return
			end
		end

		local use = { step = step, isStart = isStart, waited = waited, parts = { }, events = { } }
		if step.group then
			use.weaponSet = getWeaponSet(build, step)
			if weaponSet and weaponSet ~= use.weaponSet then
				timeline.time = timeline.time + (rotation.swapTime or 0)
			end
			weaponSet = use.weaponSet
		end
		use.start = timeline.time
		setActiveEffects(use, use.start)
		use.bleeding = bleedEnd > use.start + EPSILON -- whether the enemy bleeds; the same for all hits of the use
		use.time = 0
		if step.group then
			for _, part in ipairs(step.parts or { false }) do
				local result = calculate(step, use.weaponSet, part or nil, use.active, use.bleeding)
				use.name = result.name
				use.time = m_max(use.time, result.time)
				use.lifeCost = result.lifeCost
				use.cooldown = result.cooldown
				t_insert(use.parts, result)
			end
		else
			use.name = step.name
		end
		use.time = use.time + (step.holdTime or 0)
		use.finish = use.start + use.time
		timeline.time = use.finish
		if use.cooldown then
			cooldownEnd[cooldownKey(step)] = use.start + use.cooldown
		end

		for part in ipairs(use.parts) do
			for _, event in ipairs(calcs.getRotationHits(use)) do
				event.use, event.part = use, part
				t_insert(use.events, event)
				t_insert(flying, event)
			end
		end
		landHits(use.finish)
		for name in pairs(step.needs or { }) do
			counterValue[name] = 0
		end
		for _, counter in ipairs(rotation.counters or { }) do
			local gain = (use.lifeCost or 0) * (counter.lifeCostPercent or 0) / 100 + (counter.perUse and counter.perUse[step.group] or 0)
			counterValue[counter.name] = m_min(counterValue[counter.name] + gain, counter.maximum)
		end
		use.counters = copyTable(counterValue, true)
		for _, name in ipairs(step.removes or { }) do
			if not effectByName[name].keepUp then
				effectEnd[name] = nil
				if shownEffects[name] then
					shownEffects[name].finish = m_min(shownEffects[name].finish, use.finish)
				end
			end
		end
		for _, name in ipairs(step.applies or { }) do
			if not effectByName[name].keepUp then
				effectEnd[name] = use.finish + (effectByName[name].duration or m_huge)
				if shownEffects[name] then
					shownEffects[name].finish = m_min(shownEffects[name].finish, use.finish)
				end
				shownEffects[name] = { name = name, start = use.finish, finish = effectEnd[name] }
				t_insert(timeline.effects, shownEffects[name])
			end
		end
		t_insert(timeline.uses, use)
	end

	for _, step in ipairs(rotation.start or { }) do
		for _ = 1, step.uses or 1 do
			useStep(step, true)
		end
	end
	timeline.loopStart = timeline.time
	local function runLoop()
		local before = timeline.time
		for _, step in ipairs(rotation.steps) do
			for _ = 1, step.uses or 1 do
				useStep(step)
			end
		end
		if timeline.time <= before then
			-- Nothing took any time: wait for the first cooldown that ends
			local readyAt = m_huge
			for _, finish in pairs(cooldownEnd) do
				if finish > timeline.time + EPSILON then
					readyAt = m_min(readyAt, finish)
				end
			end
			if readyAt == m_huge then
				return false
			end
			timeline.time = readyAt
		end
		landHits(timeline.time)
		return true
	end
	while not isDone(timeline, getState) do
		if not runLoop() then
			return nil, "No step of the loop can be used"
		end
		timeline.loops = timeline.loops + 1
	end
	timeline.finish = timeline.time
	-- Hits still on their way land in the loops after this one
	while flying[1] and flying[1].use.finish <= timeline.finish + EPSILON and runLoop() do
	end
	return timeline
end

-- Length of the time covered by at least one of the intervals
local function getCoveredTime(intervals)
	t_sort(intervals, function(a, b) return a.start < b.start end)
	local covered, reached = 0, -m_huge
	for _, interval in ipairs(intervals) do
		covered = covered + m_max(interval.finish - m_max(interval.start, reached), 0)
		reached = m_max(reached, interval.finish)
	end
	return covered
end

-- Adds up the damage over time of one kind between two moments and gives it to the uses it came from.
-- Up to their limit the ailments of several skills count together, the strongest first
local function addDamageOverTime(total, kind, repeats, calculateDPS)
	local from, to = total.from, total.to
	local groups, byResult = { }, { }
	for _, use in ipairs(total.uses) do
		for _, event in ipairs(use.events) do
			if event.kind == kind and (repeats or event.start <= to + EPSILON) then
				local group = byResult[event.result]
				if not group then
					group = { kind = kind, result = event.result, ailment = event.result.ailments[kind], intervals = { }, stackTime = 0 }
					byResult[event.result] = group
					t_insert(groups, group)
				end
				group.stackTime = group.stackTime + event.count * (event.finish - event.start)
				local copies = repeats and m_ceil((event.finish - from) / total.time) or 0
				for i = 0, copies do
					local interval = { use = use, count = event.count, start = event.start - i * total.time, finish = event.finish - i * total.time }
					if repeats then
						interval.start, interval.finish = m_max(interval.start, from), m_min(interval.finish, to)
					end
					if interval.finish > interval.start then
						t_insert(group.intervals, interval)
					end
				end
			end
		end
	end

	local moments = { from, to }
	for _, group in ipairs(groups) do
		group.count = group.stackTime / getCoveredTime(group.intervals)
		group.dps = calculateDPS(kind, group.result, group.count)
		group.strength = group.ailment.strongestOnly and group.dps or group.dps / m_min(group.count, group.ailment.limit)
		for _, interval in ipairs(group.intervals) do
			t_insert(moments, m_min(m_max(interval.start, from), to))
			t_insert(moments, m_min(m_max(interval.finish, from), to))
		end
	end
	t_sort(moments)
	t_sort(groups, function(a, b) return a.strength > b.strength end)
	for i = 1, #moments - 1 do
		local start, finish = moments[i], moments[i + 1]
		if finish > start then
			local middle = (start + finish) / 2
			local isStrongest, others, dpsLeft = true, 0, data.misc.DotDpsCap
			for _, group in ipairs(groups) do
				local active, count = { }, 0
				for _, interval in ipairs(group.intervals) do
					if interval.start <= middle and interval.finish >= middle then
						t_insert(active, interval)
						count = count + interval.count
					end
				end
				local dps = 0
				if active[1] and group.ailment.strongestOnly then
					dps = isStrongest and group.dps or 0
					isStrongest = false
					active, count = { active[#active] }, active[#active].count
				elseif active[1] then
					local counted = m_max(m_min(count, group.ailment.limit - others), 0)
					dps = m_min(counted * group.strength, dpsLeft)
					dpsLeft = dpsLeft - dps
					-- Without a limit they do not take the place of others
					if group.ailment.limit < m_huge then
						others = others + counted
					end
				end
				for _, interval in ipairs(dps > 0 and active or { }) do
					local damage = dps * (finish - start) * interval.count / count
					interval.use[kind] = interval.use[kind] + damage
					total[kind] = total[kind] + damage
				end
			end
		end
	end
	return groups
end

-- Adds up the uses that finish between two moments. If the pattern repeats, what goes on after the end
-- counts too, because the same happens in every repeat; otherwise only what lands before the end counts
local function addUp(uses, from, to, repeats, calculateAilment)
	local total = { from = from, to = to, time = to - from, uses = { }, hit = 0, bleed = 0, poison = 0, ignite = 0, ailments = { } }
	for _, original in ipairs(uses) do
		if original.finish > from + EPSILON and original.finish <= to + EPSILON or repeats and original.start >= from - EPSILON and original.finish <= to + EPSILON then
			local use = copyTable(original, true)
			use.hit, use.bleed, use.poison, use.ignite = 0, 0, 0, 0
			for _, event in ipairs(use.events) do
				if event.kind == "hit" and (repeats or event.time <= to + EPSILON) then
					use.hit = use.hit + event.result.hit * event.hitDamage
				end
			end
			total.hit = total.hit + use.hit
			t_insert(total.uses, use)
		end
	end
	total.hitDPS = total.hit / total.time
	total.dps = total.hitDPS
	for _, info in ipairs(AILMENTS) do
		for _, group in ipairs(addDamageOverTime(total, info.kind, repeats, calculateAilment)) do
			t_insert(total.ailments, group)
		end
		total[info.kind .. "DPS"] = total[info.kind] / total.time
		total.dps = total.dps + total[info.kind .. "DPS"]
	end
	for _, use in ipairs(total.uses) do
		use.damage = use.hit + use.bleed + use.poison + use.ignite
	end
	total.damage = total.hit + total.bleed + total.poison + total.ignite
	return total
end

-- Enabled skills that deal damage by themselves (triggered skills, minions, totems) and are in no step
---@param build Build
---@param rotation Rotation
---@param calculateUse function
---@param add fun(kind: string, name: string, dps: number)
local function addUnusedSkills(build, rotation, calculateUse, add)
	local groups = build.skillsTab.socketGroupList
	local isUsed = { }
	for _, list in ipairs({ rotation.start or { }, rotation.steps }) do
		for _, step in ipairs(list) do
			while step do
				if step.group then
					isUsed[step.group] = isUsed[step.group] or { }
					isUsed[step.group][step.skill or groups[step.group].mainActiveSkill or 1] = true
				end
				step = step.otherwise
			end
		end
	end
	for index, group in ipairs(groups) do
		local weaponSet = build.skillsTab:GetSocketGroupWeaponSet(group)
		for skillIndex, skill in ipairs(group.enabled and group.displaySkillList or { }) do
			local flags = skill.activeEffect.statSet.skillFlags
			local isTriggered = skill.skillTypes[SkillType.Triggered] or skill.skillTypes[SkillType.InbuiltTrigger] or skill.skillData.triggered
			local kind = skill.minion and "Minions" or flags.totem and "Totem" or isTriggered and "Triggered"
			if kind and not (isUsed[index] and isUsed[index][skillIndex]) and group["set" .. weaponSet] ~= false then
				local output, env = calculateUse({ group = index, skill = skillIndex, weaponSet = weaponSet })
				-- A skill that another skill of its group sets off does nothing if no step uses that group
				if kind ~= "Triggered" or isUsed[index] or skillIndex == 1 or env.player.mainSkill.activeEffect.statSet.skillFlags.triggered then
					add(kind, skill.activeEffect.grantedEffect.name, (env.minion and env.minion.output or output).CombinedDPS or 0)
				end
			end
		end
	end
end

-- Calculates a rotation. With errors there is no DPS, only the list of errors.
-- result.notCounted names the damage of the build that is not part of the DPS, with PoB's own DPS for it
---@param build Build
---@param rotation Rotation
---@param onCalculation function? called after every calculation, when the build is in its normal state
---@return table result
function calcs.calcRotation(build, rotation, onCalculation)
	local result = { name = rotation.name, errors = validate(build, rotation), calculations = 0 }
	if result.errors[1] then
		return result
	end

	local cache = { }
	local function calculateUse(use)
		result.calculations = result.calculations + 1
		local output, env = calcs.calcRotationUse(build, use)
		if onCalculation then
			onCalculation()
		end
		return output, env
	end
	local function calculate(step, weaponSet, part, active, bleeding)
		local key = { step.group, tostring(step.skill), weaponSet, tostring(part), tostring(bleeding) }
		for _, effect in ipairs(rotation.effects or { }) do
			t_insert(key, tostring(active[effect.name]))
		end
		key = t_concat(key, "|")
		if not cache[key] then
			local use = { group = step.group, skill = step.skill, weaponSet = weaponSet, part = part }
			addEffectParameters(rotation, use, active)
			use.config.conditionEnemyBleeding = bleeding
			use.config.multiplierBleedsOnEnemy = 1
			local output, env = calculateUse(use)
			local hitsPerUse = getHitsPerUse(output, env)
			local speed = output.HitSpeed or output.Speed
			local ailments = getAilments(output, hitsPerUse)
			cache[key] = {
				name = env.player.mainSkill.activeEffect.grantedEffect.name,
				use = use,
				time = m_max(output.Time or 0, output.HitTime or 0),
				cooldown = output.Cooldown,
				lifeCost = output.LifeCost or 0,
				hit = speed and speed > 0 and output.TotalDPS / speed * hitsPerUse or 0,
				ailments = ailments,
				uncounted = getUncountedDamage(output, env, ailments),
			}
		end
		return cache[key]
	end
	local function calculateAilment(kind, useResult, count)
		local ailment = useResult.ailments[kind]
		if ailment.fixedDPS then
			return ailment.fixedDPS
		elseif ailment.singleDPS then
			return ailment.singleDPS * count * useResult.hitDamage / useResult.hits
		end
		local factor = 1
		if useResult.hitDamage ~= useResult.hits then
			count, factor = getUnequalHits(useResult, ailment, count)
		end
		local key = s_format("%.6f", count)
		if not ailment.dps[key] then
			local use = copyTable(useResult.use, true)
			use.config = copyTable(use.config, true)
			for _, info in ipairs(AILMENTS) do
				if info.kind == kind then
					use.config[info.option] = count
					ailment.dps[key] = calculateUse(use)[info.name .. "DPS"] or 0
				end
			end
		end
		return ailment.dps[key] * factor
	end

	local seen = { }
	local pattern
	local timeline, message = runTimeline(build, rotation, calculate, function(timeline, getState)
		local state = getState()
		if seen[state] then
			pattern = { from = seen[state].time, loops = timeline.loops - seen[state].loops }
			return true
		end
		seen[state] = { time = timeline.time, loops = timeline.loops }
		return timeline.loops >= MAX_LOOPS
	end)
	if not timeline then
		t_insert(result.errors, { message = message })
		return result
	end
	result.repeats = pattern ~= nil
	result.sustained = addUp(timeline.uses, pattern and pattern.from or timeline.loopStart, timeline.finish, result.repeats, calculateAilment)
	result.sustained.effects = timeline.effects
	result.sustained.loops = pattern and pattern.loops or timeline.loops
	result.dps = result.sustained.dps

	if rotation.fightLength then
		local fight = runTimeline(build, rotation, calculate, function(timeline)
			return timeline.time >= rotation.fightLength
		end)
		result.fight = addUp(fight.uses, 0, rotation.fightLength, false, calculateAilment)
		result.fight.effects = fight.effects
	end

	result.notCounted = { }
	local entries = { }
	local function addNotCounted(kind, name, dps)
		local key = kind .. "|" .. name
		if dps > 0 and not entries[key] then
			entries[key] = { kind = kind, name = name, dps = dps }
			t_insert(result.notCounted, entries[key])
		elseif dps > 0 then
			entries[key].dps = m_max(entries[key].dps, dps)
		end
	end
	for _, useResult in pairs(cache) do
		for kind, dps in pairs(useResult.uncounted) do
			addNotCounted(kind, useResult.name, dps)
		end
	end
	addUnusedSkills(build, rotation, calculateUse, addNotCounted)
	t_sort(result.notCounted, function(a, b)
		if a.dps ~= b.dps then
			return a.dps > b.dps
		end
		return a.kind .. a.name < b.kind .. b.name
	end)
	return result
end
