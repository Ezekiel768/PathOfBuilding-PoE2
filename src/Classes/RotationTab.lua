-- Path of Building
--
-- Class: Rotation Tab
-- Skill rotations of the current build: editor, results and timeline.
--
local ipairs = ipairs
local pairs = pairs
local t_insert = table.insert
local t_remove = table.remove
local t_concat = table.concat
local m_max = math.max
local m_min = math.min
local s_format = string.format

local calcs = require("Modules.Calcs")
local configOptions = require("Modules.ConfigOptions")

-- Time per frame spent on calculating rotations, in milliseconds
local frameBudget = 30
local maxNumber = 9

-- Config options an effect can set
local configList, configByVar = { }, { }
for _, varData in ipairs(configOptions) do
	if varData.var and varData.apply and type(varData.label) == "string" and not configByVar[varData.var]
		and (varData.type == "check" or varData.type == "count" or varData.type == "integer" or varData.type == "countAllowZero" or varData.type == "float") then
		local entry = { label = "^7" .. StripEscapes(varData.label):gsub("[:?]%s*$", ""), var = varData.var, type = varData.type }
		configByVar[varData.var] = entry
		t_insert(configList, entry)
	end
end

---@class RotationTab: UndoHandler, ControlHost, Control
local RotationTabClass = newClass("RotationTab", "UndoHandler", "ControlHost", "Control")

function RotationTabClass:RotationTab(build)
	self:UndoHandler()
	self:ControlHost()
	self:Control()

	self.build = build
	self.rotations = { }
	self.results = { }

	-- Rotation selection
	self.controls.rotationSelect = new("DropDownControl"):DropDownControl({ "TOPLEFT", self, "TOPLEFT" }, { 8, 8, 200, 20 }, nil, function(index)
		self:SelectRotation(self.rotations[index])
	end)
	self.controls.rotationSelect.enabled = function() return self.rotation ~= nil end
	self.controls.new = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.rotationSelect, "RIGHT" }, { 4, 0, 48, 20 }, "New", function()
		self:AddRotation({ name = "Rotation " .. #self.rotations + 1, enabled = true, start = { }, steps = { }, effects = { }, counters = { } })
	end)
	self.controls.copy = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.new, "RIGHT" }, { 4, 0, 48, 20 }, "Copy", function()
		local copy = copyTable(self.rotation)
		copy.name = copy.name .. " (Copy)"
		self:AddRotation(copy)
	end)
	self.controls.copy.enabled = function() return self.rotation ~= nil end
	self.controls.delete = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.copy, "RIGHT" }, { 4, 0, 56, 20 }, "Delete", function()
		main:OpenConfirmPopup("Delete Rotation", "Are you sure you want to delete '" .. self.rotation.name .. "'?", "Delete", function()
			local index = isValueInArray(self.rotations, self.rotation)
			t_remove(self.rotations, index)
			self:SelectRotation(self.rotations[index] or self.rotations[index - 1])
			self:Changed()
		end)
	end)
	self.controls.delete.enabled = function() return self.rotation ~= nil end
	self.controls.empty = new("LabelControl"):LabelControl({ "TOPLEFT", self, "TOPLEFT" }, { 8, 40, 0, 16 }, "^7A rotation is a chain of skill uses that repeats. Press New to make one.")
	self.controls.empty.shown = function() return self.rotation == nil end

	self.anchorRotation = new("Control"):Control({ "TOPLEFT", self, "TOPLEFT" }, { 0, 0, 0, 0 })
	self.anchorRotation.shown = function() return self.rotation ~= nil end
	local function rotationLabel(name, x, y, text)
		self.controls[name] = new("LabelControl"):LabelControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { x, y, 0, 16 }, "^7" .. text)
	end
	rotationLabel("nameLabel", 8, 38, "Name:")
	self.controls.name = new("EditControl"):EditControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 56, 36, 152, 20 }, "", nil, "%c", 50, function(buf)
		self.rotation.name = buf
		self:UpdateRotationSelect()
		self:Changed(true)
	end)
	self.controls.enabled = new("CheckBoxControl"):CheckBoxControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 212, 36, 20 }, "Calculate", function(state)
		self.rotation.enabled = state
		self:Changed()
	end, "Calculates this rotation and shows it in the summary on the left.")
	self.controls.enabled.labelRight = true
	rotationLabel("fightLengthLabel", 338, 38, "Fight Length (s):")
	self.controls.fightLength = self:NewNumberEdit(self.anchorRotation, { 452, 36, 60, 20 }, function(value)
		self.rotation.fightLength = value and value > 0 and value or nil
	end)
	self.controls.fightLength.tooltipText = "Optional. Also calculates the DPS over a fight of this length, including the steps at the start."
	rotationLabel("swapTimeLabel", 530, 38, "Weapon Swap (s):")
	self.controls.swapTime = self:NewNumberEdit(self.anchorRotation, { 652, 36, 60, 20 }, function(value)
		self.rotation.swapTime = value
	end)
	self.controls.swapTime.tooltipText = "Extra time each time the weapon set changes."
	self.controls.result = new("LabelControl"):LabelControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 384, 10, 0, 16 }, function()
		return self:GetResultText()
	end)
	self.controls.notCounted = new("LabelControl"):LabelControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 338, 62, 0, 16 }, function()
		return self:GetNotCountedText()
	end)
	self.notCountedTooltip = new("Tooltip"):Tooltip()

	-- Steps
	self.stepInfo = { }
	self.controls.stepList = self:NewList({ 8, 84, 310, 232 }, "^7Steps:", "step")
	self.controls.stepList.colList = { { width = 170 }, { width = 34 }, { width = 42 }, { width = 44 } }
	self.controls.stepList.colLabels = true
	self.controls.stepList.colList[1].label = "Skill"
	self.controls.stepList.colList[2].label = "Set"
	self.controls.stepList.colList[3].label = "Uses"
	self.controls.stepList.colList[4].label = "Damage"
	self.controls.stepList.GetRowValue = function(_, column, index, step)
		return self:GetStepRowValue(column, step)
	end
	self.controls.stepList.OverrideSelectIndex = function(_, index)
		return self.controls.stepList.list[index].header ~= nil
	end
	self.controls.stepList.AddValueTooltip = function(_, tooltip, index, step)
		tooltip:Clear()
		if self.stepErrors and self.stepErrors[step] then
			tooltip:AddLine(16, colorCodes.NEGATIVE .. self.stepErrors[step])
		end
	end
	self.controls.addStart = new("ButtonControl"):ButtonControl({ "TOPLEFT", self.controls.stepList, "BOTTOMLEFT" }, { 0, 4, 82, 20 }, "Add to Start", function()
		self:AddStep(self.rotation.start)
	end)
	self.controls.addStart.tooltipText = "Adds a step that is used once, before the loop."
	self.controls.addLoop = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.addStart, "RIGHT" }, { 4, 0, 82, 20 }, "Add to Loop", function()
		self:AddStep(self.rotation.steps)
	end)
	self.controls.up = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.addLoop, "RIGHT" }, { 4, 0, 32, 20 }, "Up", function()
		self:MoveStep(-1)
	end)
	self.controls.up.enabled = function() return self:CanMoveStep(-1) end
	self.controls.down = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.up, "RIGHT" }, { 4, 0, 46, 20 }, "Down", function()
		self:MoveStep(1)
	end)
	self.controls.down.enabled = function() return self:CanMoveStep(1) end
	self.controls.deleteStep = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.down, "RIGHT" }, { 4, 0, 52, 20 }, "Delete", function()
		self:DeleteSelected("step")
	end)
	self.controls.deleteStep.enabled = function() return self.selKind == "step" end

	-- Effects
	self.controls.effectList = self:NewList({ 8, 364, 310, 132 }, "^7Effects:", "effect")
	self.controls.effectList.GetRowValue = function(_, column, index, effect)
		local text = effect.name
		if effect.keepUp then
			text = text .. "  ^8(always)"
		elseif effect.duration then
			text = text .. s_format("  ^8(%g s)", effect.duration)
		end
		return (self.stepErrors and self.stepErrors[effect] and colorCodes.NEGATIVE or "^7") .. text
	end
	self.controls.addEffect = new("ButtonControl"):ButtonControl({ "TOPLEFT", self.controls.effectList, "BOTTOMLEFT" }, { 0, 4, 82, 20 }, "Add Effect", function()
		local effect = { id = self:GetNewId(self.rotation.effects), name = "Effect " .. #self.rotation.effects + 1, config = { }, groups = { } }
		t_insert(self.rotation.effects, effect)
		self:Changed()
		self:Select("effect", effect)
	end)
	self.controls.addEffect.tooltipText = "An effect is a buff or debuff that steps start and end,\nmade of Configuration options, modifiers and skills."
	self.controls.deleteEffect = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.addEffect, "RIGHT" }, { 4, 0, 52, 20 }, "Delete", function()
		self:DeleteSelected("effect")
	end)
	self.controls.deleteEffect.enabled = function() return self.selKind == "effect" end

	-- Counters
	self.controls.counterList = self:NewList({ 8, 544, 310, 58 }, "^7Counters:", "counter")
	self.controls.counterList.GetRowValue = function(_, column, index, counter)
		return "^7" .. counter.name .. s_format("  ^8(up to %g)", counter.maximum)
	end
	self.controls.addCounter = new("ButtonControl"):ButtonControl({ "TOPLEFT", self.controls.counterList, "BOTTOMLEFT" }, { 0, 4, 82, 20 }, "Add Counter", function()
		local counter = { id = self:GetNewId(self.rotation.counters), name = "Counter " .. #self.rotation.counters + 1, maximum = 100, gains = { } }
		t_insert(self.rotation.counters, counter)
		self:Changed()
		self:Select("counter", counter)
	end)
	self.controls.addCounter.tooltipText = "A counter is filled by skills and emptied by the step that needs it, such as Glory."
	self.controls.deleteCounter = new("ButtonControl"):ButtonControl({ "LEFT", self.controls.addCounter, "RIGHT" }, { 4, 0, 52, 20 }, "Delete", function()
		self:DeleteSelected("counter")
	end)
	self.controls.deleteCounter.enabled = function() return self.selKind == "counter" end

	self:CreateStepControls()
	self:CreateEffectControls()
	self:CreateCounterControls()

	-- Timeline
	self.controls.timelineLabel = new("LabelControl"):LabelControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 334, 404, 0, 16 }, "^7Timeline:")
	self.controls.timelineSelect = new("DropDownControl"):DropDownControl({ "LEFT", self.controls.timelineLabel, "RIGHT" }, { 8, 0, 130, 20 }, { "Loop", "Fight" }, function(index)
		self.showFight = index == 2
	end)
	self.controls.timelineSelect.shown = function()
		local result = self.results[self.rotation]
		return result and result.fight ~= nil
	end
	self.controls.timeline = new("RotationTimelineControl"):RotationTimelineControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 334, 428, 0, 0 }, function(tooltip, use, total)
		self:AddUseTooltip(tooltip, use, total)
	end)
	self.controls.timeline.width = function() return m_max(self.width - 342, 300) end
	self.controls.timeline.height = function() return m_max(self.height - 436, 100) end
	return self
end

function RotationTabClass:NewNumberEdit(anchor, rect, setValue)
	return new("EditControl"):EditControl({ "TOPLEFT", anchor, "TOPLEFT" }, rect, "", nil, "^%d.", maxNumber, function(buf)
		setValue(tonumber(buf))
		self:Changed(true)
	end)
end

function RotationTabClass:NewList(rect, label, kind)
	local list = new("ListControl"):ListControl({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, rect, 18, "VERTICAL", false)
	list.label = label
	list.OnSelect = function(_, index, value)
		self:Select(kind, value)
	end
	list.OnSelDelete = function()
		self:DeleteSelected(kind)
	end
	return list
end

-- Details of the selected step, effect or counter

function RotationTabClass:NewDetailAnchor(kind)
	local anchor = new("Control"):Control({ "TOPLEFT", self.anchorRotation, "TOPLEFT" }, { 334, 86, 0, 0 })
	anchor.shown = function() return self.rotation ~= nil and self.selKind == kind end
	local function addLabel(name, x, y, text, shown)
		self.controls[name] = new("LabelControl"):LabelControl({ "TOPLEFT", anchor, "TOPLEFT" }, { x, y + 2, 0, 16 }, "^7" .. text)
		if shown then
			self.controls[name].shown = shown
		end
	end
	self.controls[kind .. "Error"] = new("LabelControl"):LabelControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 420, 2, 0, 16 }, function()
		local message = self.stepErrors and self.stepErrors[self.selValue]
		return message and colorCodes.NEGATIVE .. message or ""
	end)
	return anchor, addLabel
end

function RotationTabClass:CreateStepControls()
	local anchor, addLabel = self:NewDetailAnchor("step")
	self.stepAnchor = anchor
	local function isSkill() return self.selValue.skill ~= nil end
	addLabel("stepSkillLabel", 0, 0, "Skill:")
	self.controls.stepSkill = new("DropDownControl"):DropDownControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 0, 280, 20 }, nil, function(index, value)
		local step = self.selValue
		step.skill = value.group and self:NewSkillRef(value)
		step.weaponSet = value.group and self.build.skillsTab:GetSocketGroupWeaponSet(value.group)
		step.parts = { }
		self:RefreshDetails()
		self:Changed()
	end)
	addLabel("stepNameLabel", 0, 24, "Name:", function() return not isSkill() end)
	self.controls.stepName = new("EditControl"):EditControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 24, 280, 20 }, "", nil, "%c", 50, function(buf)
		self.selValue.name = buf
		self:Changed(true)
	end)
	self.controls.stepName.shown = function() return not isSkill() end
	addLabel("stepWeaponSetLabel", 0, 24, "Weapon Set:", isSkill)
	self.controls.stepWeaponSet = new("DropDownControl"):DropDownControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 24, 80, 20 }, nil, function(index, value)
		self.selValue.weaponSet = value.set
		self:Changed()
	end)
	self.controls.stepWeaponSet.shown = isSkill
	addLabel("stepUsesLabel", 0, 48, "Uses:")
	self.controls.stepUses = new("EditControl"):EditControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 48, 80, 20 }, "", nil, "%D", 3, function(buf)
		self.selValue.uses = m_max(tonumber(buf) or 1, 1)
		self:Changed(true)
	end)
	addLabel("stepHoldLabel", 0, 72, "Hold Time (s):")
	self.controls.stepHold = self:NewNumberEdit(anchor, { 120, 72, 80, 20 }, function(value)
		self.selValue.holdTime = value and value > 0 and value or nil
	end)
	self.controls.stepHold.tooltipText = "Extra time after the normal use time, such as for holding down a skill."
	addLabel("stepNeedsLabel", 0, 96, "Needs:")
	self.controls.stepNeeds = self:NewNumberEdit(anchor, { 120, 96, 80, 20 }, function(value)
		self.selValue.needs = value
	end)
	self.controls.stepNeeds.enabled = function() return self.selValue.counter ~= nil end
	self.controls.stepCounter = new("DropDownControl"):DropDownControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 204, 96, 196, 20 }, nil, function(index, value)
		local step = self.selValue
		step.counter = value.id
		step.needs = value.id and value.maximum
		self:RefreshDetails()
		self:Changed()
	end)
	self.controls.stepCounter.tooltipText = "The use empties the counter."
	addLabel("stepNotReadyLabel", 0, 120, "If Not Ready:")
	self.controls.stepNotReady = new("DropDownControl"):DropDownControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 120, 280, 20 }, {
		{ label = "Skip it", value = "skip" },
		{ label = "Wait for it", value = "wait" },
		{ label = "Use another step instead", value = "otherwise" },
	}, function(index, value)
		local step = self.selValue
		step.ifNotReady = value.value
		step.otherwise = value.value == "otherwise" and (step.otherwise or self:NewStep()) or nil
		self:RefreshLists()
		self:Changed()
	end)
	self.controls.stepNotReady.tooltipText = "A step is ready when its cooldown is over and its counter is full enough."
	addLabel("stepPartsLabel", 0, 148, "Parts:", isSkill)
	addLabel("stepEffectsLabel", 420, 24, "Starts   Ends   Effect")
	self.controls.stepEffectsLabel.shown = function() return self.rotation.effects[1] ~= nil end
end

-- Makes sure there is a row of controls for each value of the selection
function RotationTabClass:GetRowControl(name, index, create)
	local control = self.controls[name .. index]
	if not control then
		control = create(index)
		self.controls[name .. index] = control
	end
	return control
end

function RotationTabClass:RefreshStepParts(step)
	local activeSkill = step.skill and select(2, self:FindSkill(step.skill))
	local statSets = activeSkill and activeSkill.activeEffect.grantedEffect.statSets or { }
	self.partCount = #statSets
	for index, statSet in ipairs(statSets) do
		local control = self:GetRowControl("stepPart", index, function()
			local newControl = new("CheckBoxControl"):CheckBoxControl({ "TOPLEFT", self.stepAnchor, "TOPLEFT" }, { 120, 124 + index * 22, 20 }, "", function(state)
				self.selValue.parts[index] = state or nil
				self:Changed()
			end, "Parts that happen in this use. With none ticked, the part chosen on the gem is used.")
			newControl.labelRight = true
			newControl.shown = function() return self.selValue.skill ~= nil and index <= self.partCount end
			return newControl
		end)
		control.label = "^7" .. (statSet.label or activeSkill.activeEffect.grantedEffect.name)
		control.labelWidth = DrawStringWidth(16, "VAR", control.label) + 5
		control.state = step.parts[index]
	end
end

function RotationTabClass:RefreshStepEffects(step)
	for index, effect in ipairs(self.rotation.effects) do
		for offset, field in ipairs({ "applies", "removes" }) do
			local control = self:GetRowControl("stepEffect" .. field, index, function()
				local newControl = new("CheckBoxControl"):CheckBoxControl({ "TOPLEFT", self.stepAnchor, "TOPLEFT" }, { 376 + offset * 48, 24 + index * 22, 20 }, nil, function(state)
					self.selValue[field][self.rotation.effects[index].id] = state or nil
					self:Changed()
				end)
				newControl.shown = function() return index <= #self.rotation.effects end
				return newControl
			end)
			control.state = step[field][effect.id]
		end
		self:GetRowControl("stepEffectName", index, function()
			local newControl = new("LabelControl"):LabelControl({ "TOPLEFT", self.stepAnchor, "TOPLEFT" }, { 520, 26 + index * 22, 0, 16 }, function()
				return "^7" .. self.rotation.effects[index].name
			end)
			newControl.shown = function() return index <= #self.rotation.effects end
			return newControl
		end)
	end
end

function RotationTabClass:CreateEffectControls()
	local anchor, addLabel = self:NewDetailAnchor("effect")
	self.effectAnchor = anchor
	addLabel("effectNameLabel", 0, 0, "Name:")
	self.controls.effectName = new("EditControl"):EditControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 0, 180, 20 }, "", nil, "%c", 50, function(buf)
		self.selValue.name = buf
		self:Changed(true)
	end)
	addLabel("effectDurationLabel", 0, 24, "Duration (s):")
	self.controls.effectDuration = self:NewNumberEdit(anchor, { 120, 24, 80, 20 }, function(value)
		self.selValue.duration = value and value > 0 and value or nil
	end)
	self.controls.effectDuration.tooltipText = "Without a duration, the effect lasts until a step ends it."
	addLabel("effectKeepUpLabel", 0, 48, "Always Active:")
	self.controls.effectKeepUp = new("CheckBoxControl"):CheckBoxControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 120, 48, 20 }, nil, function(state)
		self.selValue.keepUp = state or nil
		self:Changed()
	end, "Active from the start and never ends, for buffs you refresh outside the rotation.")
	addLabel("effectOnEnemyLabel", 164, 48, "On the Enemy:")
	self.controls.effectOnEnemy = new("CheckBoxControl"):CheckBoxControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 280, 48, 20 }, nil, function(state)
		self.selValue.onEnemy = state or nil
		self:Changed()
	end, "An effect on you counts for skills you use while it is active.\nAn effect on the enemy counts for hits that land while it is active.")
	addLabel("effectExtraHitsLabel", 0, 72, "Extra Hits:")
	self.controls.effectExtraHits = self:NewNumberEdit(anchor, { 120, 72, 58, 20 }, function(value)
		self.selValue.extraHits = value and value > 0 and value or nil
	end)
	self.controls.effectExtraHits.tooltipText = "Hits that are added to each use while the effect is active,\nsuch as afterimages Path of Building does not calculate."
	addLabel("effectExtraHitDamageLabel", 182, 72, "Damage %:")
	self.controls.effectExtraHitDamage = self:NewNumberEdit(anchor, { 256, 72, 58, 20 }, function(value)
		self.selValue.extraHitDamage = value
	end)
	self.controls.effectExtraHitDamage.tooltipText = "Damage of the extra hits, as a percentage of the skill's own hit.\nEchoes deal 50% less damage: enter 50. Empty means 100."
	addLabel("effectModifiersLabel", 0, 100, "Modifiers:")
	self.controls.effectModifiers = new("EditControl"):EditControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 0, 122, 300, 130 }, "", nil, "^%C\t\n", nil, function(buf)
		self.selValue.modifiers = buf:match("%S") and buf or nil
		self:Changed(true)
	end, 16)
	self.controls.effectModifiers.tooltipText = "One modifier per line, such as: 15% more Damage"
	addLabel("effectConfigLabel", 320, 24, "Configuration options:")
	addLabel("effectGroupsLabel", 320, 0, "Skills only enabled while active:")
	self.controls.effectGroupsLabel.y = function() return 60 + (#self.selValue.config + 1) * 24 end
end

function RotationTabClass:RefreshEffectConfig(effect)
	for index = 1, #effect.config + 1 do
		local entry = effect.config[index]
		local select = self:GetRowControl("effectConfig", index, function()
			local control = new("DropDownControl"):DropDownControl({ "TOPLEFT", self.effectAnchor, "TOPLEFT" }, { 320, 22 + index * 24, 280, 20 }, nil, function(listIndex, value)
				local config = self.selValue.config
				if value.var then
					config[index] = { var = value.var, value = value.type == "check" or 1 }
				else
					t_remove(config, index)
				end
				self:RefreshDetails()
				self:Changed()
			end)
			control.maxDroppedWidth = 600
			control.enableDroppedWidth = true
			control.shown = function() return index <= #self.selValue.config + 1 end
			return control
		end)
		local list = { { label = entry and "^8Remove" or "^8Add an option..." } }
		for _, option in ipairs(configList) do
			t_insert(list, option)
		end
		select:SetList(list)
		select.selIndex = 1
		if entry then
			select:SelByValue(entry.var, "var")
		end
		local edit = self:GetRowControl("effectConfigValue", index, function()
			local control = new("EditControl"):EditControl({ "TOPLEFT", self.effectAnchor, "TOPLEFT" }, { 604, 22 + index * 24, 70, 20 }, "", nil, "^%d.", maxNumber, function(buf)
				self.selValue.config[index].value = tonumber(buf) or 0
				self:Changed(true)
			end)
			control.shown = function()
				local shownEntry = self.selValue.config[index]
				return shownEntry ~= nil and shownEntry.value ~= true
			end
			return control
		end)
		edit:SetText(entry and entry.value ~= true and entry.value or "")
	end
end

-- Rows that select a skill, each with an optional number
function RotationTabClass:RefreshSkillRows(name, anchor, rows, field, getY, amount)
	for index = 1, #rows + 1 do
		local entry = rows[index]
		local select = self:GetRowControl(name, index, function()
			local control = new("DropDownControl"):DropDownControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 320, 0, 280, 20 }, nil, function(listIndex, value)
				local list = self.selValue[field]
				if value.group then
					list[index] = { skill = self:NewSkillRef(value), amount = amount and (list[index] and list[index].amount or 1) or nil }
				elseif list[index] then
					t_remove(list, index)
				end
				self:RefreshDetails()
				self:Changed()
			end)
			control.y = function() return getY() + index * 24 end
			control.shown = function() return index <= #self.selValue[field] + 1 end
			return control
		end)
		self:SetSkillList(select, entry and entry.skill, entry and "^8Remove" or "^8Add a skill...")
		if amount then
			local edit = self:GetRowControl(name .. "Amount", index, function()
				local control = self:NewNumberEdit(anchor, { 604, 0, 70, 20 }, function(value)
					self.selValue[field][index].amount = value or 0
				end)
				control.y = function() return getY() + index * 24 end
				control.shown = function() return self.selValue[field][index] ~= nil end
				return control
			end)
			edit:SetText(entry and entry.amount or "")
		end
	end
end

function RotationTabClass:CreateCounterControls()
	local anchor, addLabel = self:NewDetailAnchor("counter")
	self.counterAnchor = anchor
	addLabel("counterNameLabel", 0, 0, "Name:")
	self.controls.counterName = new("EditControl"):EditControl({ "TOPLEFT", anchor, "TOPLEFT" }, { 150, 0, 150, 20 }, "", nil, "%c", 50, function(buf)
		self.selValue.name = buf
		self:Changed(true)
	end)
	local function addNumber(index, field, label, tooltip, default)
		addLabel("counter" .. field .. "Label", 0, index * 24, label)
		self.controls["counter" .. field] = self:NewNumberEdit(anchor, { 150, index * 24, 80, 20 }, function(value)
			self.selValue[field] = value or default
		end)
		self.controls["counter" .. field].tooltipText = tooltip
	end
	addNumber(1, "maximum", "Maximum:", nil, 0)
	addNumber(2, "initial", "Value at Start:")
	addNumber(3, "lifeCostPercent", "% of Life Cost:", "Gained by every use, as a percentage of its Life Cost.")
	addLabel("counterGainsLabel", 320, 24, "Gained per use of a skill:")
end

function RotationTabClass:RefreshDetails()
	local value = self.selValue
	if self.selKind == "step" then
		self:SetSkillList(self.controls.stepSkill, value.skill, "No skill, only effects")
		self.controls.stepName:SetText(value.name or "")
		local sets = { }
		local group = value.skill and self:FindSkill(value.skill)
		for set = 1, 3 do
			if set == value.weaponSet or group and group["set" .. set] ~= false and set <= self.build.itemsTab:GetWeaponSetCount() then
				t_insert(sets, { label = "Set " .. set, set = set })
			end
		end
		self.controls.stepWeaponSet:SetList(sets)
		self.controls.stepWeaponSet:SelByValue(value.weaponSet, "set")
		self.controls.stepUses:SetText(value.uses or 1)
		self.controls.stepHold:SetText(value.holdTime or "")
		self.controls.stepNeeds:SetText(value.needs or "")
		local counters = { { label = "Nothing" } }
		for _, counter in ipairs(self.rotation.counters) do
			t_insert(counters, { label = counter.name, id = counter.id, maximum = counter.maximum })
		end
		self.controls.stepCounter:SetList(counters)
		self.controls.stepCounter.selIndex = 1
		self.controls.stepCounter:SelByValue(value.counter, "id")
		self.controls.stepNotReady:SelByValue(value.ifNotReady or "skip", "value")
		self:RefreshStepParts(value)
		self:RefreshStepEffects(value)
	elseif self.selKind == "effect" then
		self.controls.effectName:SetText(value.name)
		self.controls.effectDuration:SetText(value.duration or "")
		self.controls.effectKeepUp.state = value.keepUp
		self.controls.effectOnEnemy.state = value.onEnemy
		self.controls.effectExtraHits:SetText(value.extraHits or "")
		self.controls.effectExtraHitDamage:SetText(value.extraHitDamage or "")
		self.controls.effectModifiers:SetText(value.modifiers or "")
		self:RefreshEffectConfig(value)
		self:RefreshSkillRows("effectGroup", self.effectAnchor, value.groups, "groups", function() return 58 + (#self.selValue.config + 1) * 24 end)
	elseif self.selKind == "counter" then
		self.controls.counterName:SetText(value.name)
		for _, field in ipairs({ "maximum", "initial", "lifeCostPercent" }) do
			self.controls["counter" .. field]:SetText(value[field] or "")
		end
		self:RefreshSkillRows("counterGain", self.counterAnchor, value.gains, "gains", function() return 22 end, true)
	end
end

-- Links between steps and skills. A skill group gets an id once a rotation uses it, so it can move in the list

function RotationTabClass:NewSkillRef(entry)
	local group = entry.group
	if not group.rotationId then
		local id = 0
		for _, skillSet in pairs(self.build.skillsTab.skillSets) do
			for _, other in pairs(skillSet.socketGroupList) do
				id = m_max(id, other.rotationId or 0)
			end
		end
		group.rotationId = id + 1
		self.build.skillsTab.modFlag = true
	end
	return { groupId = group.rotationId, skillId = entry.skillId, name = entry.name }
end

-- Returns the group, active skill, index of the group and index of the skill
function RotationTabClass:FindSkill(ref)
	local function findInGroup(group)
		for index, activeSkill in ipairs(group.displaySkillList or { }) do
			if activeSkill.activeEffect.grantedEffect.id == ref.skillId then
				return activeSkill, index
			end
		end
	end
	local onlyGroup, onlyIndex
	for groupIndex, group in ipairs(self.build.skillsTab.socketGroupList) do
		local activeSkill, skillIndex = findInGroup(group)
		if group.rotationId == ref.groupId then
			if activeSkill or not group.enabled then
				return group, activeSkill, groupIndex, skillIndex
			end
		elseif activeSkill and not group.rotationId then
			onlyIndex = not onlyGroup and groupIndex or nil
			onlyGroup = onlyGroup or group
		end
	end
	-- The group was replaced, such as by importing the character: use the new one if there is no doubt
	if onlyIndex then
		onlyGroup.rotationId = ref.groupId
		local activeSkill, skillIndex = findInGroup(onlyGroup)
		return onlyGroup, activeSkill, onlyIndex, skillIndex
	end
end

function RotationTabClass:SetSkillList(control, ref, noneLabel)
	local list = { { label = noneLabel } }
	local names = { }
	for _, group in ipairs(self.build.skillsTab.socketGroupList) do
		for _, activeSkill in ipairs(group.enabled and group.displaySkillList or { }) do
			local grantedEffect = activeSkill.activeEffect.grantedEffect
			names[grantedEffect.name] = (names[grantedEffect.name] or 0) + 1
			t_insert(list, { group = group, skillId = grantedEffect.id, name = grantedEffect.name })
		end
	end
	local found = ref and self:FindSkill(ref)
	control.selIndex = 1
	for index, entry in ipairs(list) do
		if entry.group then
			entry.label = "^7" .. entry.name
			if names[entry.name] > 1 then
				entry.label = entry.label .. "  ^8(" .. self.build.skillsTab:GetSocketGroupWeaponSetLabel(entry.group) .. ")"
			end
			if entry.group == found and entry.skillId == ref.skillId then
				control.selIndex = index
			end
		end
	end
	if ref and control.selIndex == 1 then
		t_insert(list, { label = colorCodes.NEGATIVE .. ref.name .. " (not found)" })
		control.selIndex = #list
	end
	control:SetList(list)
end

-- Editing

function RotationTabClass:NewStep()
	return { applies = { }, removes = { }, parts = { }, uses = 1, name = "New step" }
end

function RotationTabClass:GetNewId(list)
	local id = 0
	for _, entry in ipairs(list) do
		id = m_max(id, entry.id)
	end
	return id + 1
end

-- Called after every change. Typing changes no lists
function RotationTabClass:Changed(isTyping)
	if not isTyping then
		self:RefreshLists()
	end
	self:AddUndoState()
	self.recalculate = true
end

function RotationTabClass:AddRotation(rotation)
	t_insert(self.rotations, rotation)
	self:SelectRotation(rotation)
	self:Changed()
end

function RotationTabClass:UpdateRotationSelect()
	local list = { }
	for index, rotation in ipairs(self.rotations) do
		list[index] = "^7" .. rotation.name
	end
	self.controls.rotationSelect:SetList(list)
	self.controls.rotationSelect.selIndex = isValueInArray(self.rotations, self.rotation) or 1
end

function RotationTabClass:SelectRotation(rotation)
	self.rotation = rotation
	self.selKind, self.selValue = nil, nil
	self.stepErrors = nil
	self:UpdateRotationSelect()
	if rotation then
		self.controls.name:SetText(rotation.name)
		self.controls.enabled.state = rotation.enabled
		self.controls.fightLength:SetText(rotation.fightLength or "")
		self.controls.swapTime:SetText(rotation.swapTime or "")
		self:RefreshLists()
		local step = rotation.start[1] or rotation.steps[1]
		if step then
			self:Select("step", step)
		end
	end
	self:RefreshErrors()
end

function RotationTabClass:RefreshLists()
	if not self.rotation then
		return
	end
	local list = { }
	self.stepInfo = { }
	local number = 0
	local function addSteps(steps, header)
		t_insert(list, header)
		for _, step in ipairs(steps) do
			number = number + 1
			t_insert(list, step)
			self.stepInfo[step] = { number = number, list = steps }
			local parent, depth = step, 1
			while parent.otherwise do
				t_insert(list, parent.otherwise)
				self.stepInfo[parent.otherwise] = { parent = parent, depth = depth }
				parent, depth = parent.otherwise, depth + 1
			end
		end
	end
	if self.rotation.start[1] then
		addSteps(self.rotation.start, { header = "Once at the start" })
	end
	addSteps(self.rotation.steps, { header = "Loop" })
	self.controls.stepList.list = list
	self.controls.effectList.list = self.rotation.effects
	self.controls.counterList.list = self.rotation.counters
	for _, kind in ipairs({ "step", "effect", "counter" }) do
		local control = self.controls[kind .. "List"]
		control.selIndex = self.selKind == kind and isValueInArray(control.list, self.selValue) or nil
		control.selValue = control.selIndex and self.selValue or nil
	end
end

function RotationTabClass:Select(kind, value)
	self.selKind, self.selValue = kind, value
	self:RefreshLists()
	self:RefreshDetails()
end

function RotationTabClass:AddStep(steps)
	local step = self:NewStep()
	local info = self.selKind == "step" and self.stepInfo[self.selValue]
	while info and info.parent do
		info = self.stepInfo[info.parent]
	end
	local index = info and info.list == steps and isValueInArray(steps, self.selValue)
	t_insert(steps, index and index + 1 or #steps + 1, step)
	self:Changed()
	self:Select("step", step)
end

function RotationTabClass:CanMoveStep(offset)
	local info = self.selKind == "step" and self.stepInfo[self.selValue]
	return info and info.list and info.list[isValueInArray(info.list, self.selValue) + offset] ~= nil
end

function RotationTabClass:MoveStep(offset)
	local steps = self.stepInfo[self.selValue].list
	local index = isValueInArray(steps, self.selValue)
	steps[index], steps[index + offset] = steps[index + offset], steps[index]
	self:Changed()
end

-- Calls func for every step, including the ones used instead of another
function RotationTabClass:ForEachStep(func)
	for _, steps in ipairs({ self.rotation.start, self.rotation.steps }) do
		for _, step in ipairs(steps) do
			while step do
				func(step)
				step = step.otherwise
			end
		end
	end
end

function RotationTabClass:DeleteSelected(kind)
	local value = self.selValue
	if self.selKind ~= kind then
		return
	end
	local list = kind == "effect" and self.rotation.effects or self.rotation.counters
	if kind == "step" then
		local info = self.stepInfo[value]
		list = info.list
		if info.parent then
			info.parent.otherwise = value.otherwise
			if not value.otherwise then
				info.parent.ifNotReady = "skip"
			end
		end
	elseif kind == "effect" then
		self:ForEachStep(function(step)
			step.applies[value.id] = nil
			step.removes[value.id] = nil
		end)
	else
		self:ForEachStep(function(step)
			if step.counter == value.id then
				step.counter, step.needs = nil, nil
			end
		end)
	end
	local selectNext
	if list then
		local index = isValueInArray(list, value)
		t_remove(list, index)
		selectNext = list[index] or list[index - 1]
	end
	self.selKind, self.selValue = nil, nil
	self:Changed()
	if selectNext then
		self:Select(kind, selectNext)
	end
end

-- Calculation

-- Translates a rotation to what the calculation needs. Every step keeps its source
function RotationTabClass:GetCalculationInput(rotation)
	local input = { name = rotation.name, start = { }, steps = { }, effects = { }, counters = { }, fightLength = rotation.fightLength, swapTime = rotation.swapTime }
	local effectNames, counterNames = { }, { }
	local function getUniqueName(names, name)
		local used = { }
		for _, other in pairs(names) do
			used[other] = true
		end
		local unique, number = name, 2
		while used[unique] do
			unique = name .. " (" .. number .. ")"
			number = number + 1
		end
		return unique
	end
	-- 0 is no group, so the calculation reports a missing skill
	local function getGroupIndex(skill)
		return (select(3, self:FindSkill(skill))) or 0
	end
	for index, effect in ipairs(rotation.effects) do
		effectNames[effect.id] = getUniqueName(effectNames, effect.name)
		local groups, config = { }, { }
		for _, entry in ipairs(effect.groups) do
			t_insert(groups, getGroupIndex(entry.skill))
		end
		for _, entry in ipairs(effect.config) do
			config[entry.var] = entry.value
		end
		input.effects[index] = { source = effect, name = effectNames[effect.id], duration = effect.duration, keepUp = effect.keepUp, onEnemy = effect.onEnemy, extraHits = effect.extraHits, extraHitDamage = effect.extraHitDamage, modifiers = effect.modifiers, config = config, groups = groups }
	end
	for index, counter in ipairs(rotation.counters) do
		counterNames[counter.id] = getUniqueName(counterNames, counter.name)
		local perUse = { }
		for _, entry in ipairs(counter.gains) do
			local group = getGroupIndex(entry.skill)
			perUse[group] = (perUse[group] or 0) + entry.amount
		end
		input.counters[index] = { source = counter, name = counterNames[counter.id], maximum = counter.maximum, start = counter.initial, lifeCostPercent = counter.lifeCostPercent, perUse = perUse }
	end
	local function getStep(step)
		local out = { source = step, name = step.name, uses = step.uses, holdTime = step.holdTime, weaponSet = step.weaponSet, applies = { }, removes = { } }
		if step.skill then
			local _, _, groupIndex, skillIndex = self:FindSkill(step.skill)
			out.group, out.skill = groupIndex or 0, skillIndex
			local parts = { }
			for part in pairsSortByKey(step.parts) do
				t_insert(parts, part)
			end
			out.parts = parts[1] and parts
		end
		-- In the order of the list, so the same input always gives the same result
		for _, effect in ipairs(rotation.effects) do
			if step.applies[effect.id] then
				t_insert(out.applies, effectNames[effect.id])
			end
			if step.removes[effect.id] then
				t_insert(out.removes, effectNames[effect.id])
			end
		end
		if step.counter then
			out.needs = { [counterNames[step.counter]] = step.needs or 0 }
		end
		out.ifNotReady = step.ifNotReady
		out.otherwise = step.otherwise and getStep(step.otherwise)
		return out
	end
	for index, step in ipairs(rotation.start) do
		input.start[index] = getStep(step)
	end
	for index, step in ipairs(rotation.steps) do
		input.steps[index] = getStep(step)
	end
	return input
end

-- Calculates all enabled rotations, a part of the work per frame. Until it is done the old results stay
function RotationTabClass:UpdateResults()
	local build = self.build
	if self.calcRevision ~= build.outputRevision or self.recalculate then
		self.calcRevision = build.outputRevision
		self.recalculate = false
		self.calculating = coroutine.create(function()
			for _, rotation in ipairs(self.rotations) do
				if rotation.enabled then
					self.results[rotation] = calcs.calcRotation(build, self:GetCalculationInput(rotation), coroutine.yield)
				end
			end
		end)
	end
	if not self.calculating then
		return
	end
	local start = GetTime()
	repeat
		local ok, message = coroutine.resume(self.calculating)
		if not ok then
			self.calculating = nil
			launch:ShowErrMsg("^1Error calculating a rotation: %s", message)
			break
		elseif coroutine.status(self.calculating) == "dead" then
			self.calculating = nil
		end
	until not self.calculating or GetTime() - start > frameBudget
	if not self.calculating then
		for rotation in pairs(self.results) do
			if not rotation.enabled or not isValueInArray(self.rotations, rotation) then
				self.results[rotation] = nil
			end
		end
		self:RefreshErrors()
		self:RefreshStepStats()
		build:RefreshStatList()
	end
end

function RotationTabClass:RefreshErrors()
	self.stepErrors = { }
	local result = self.results[self.rotation]
	for _, err in ipairs(result and result.errors or { }) do
		local source = err.step and err.step.source or err.effect and err.effect.source
		if source then
			self.stepErrors[source] = err.message
		end
	end
end

function RotationTabClass:GetShownTotal()
	local result = self.results[self.rotation]
	return result and (self.showFight and result.fight or result.sustained)
end

-- Uses and damage of each step in the shown total
function RotationTabClass:RefreshStepStats()
	self.stepStats = { }
	self.stepStatsTotal = self:GetShownTotal()
	for _, use in ipairs(self.stepStatsTotal and self.stepStatsTotal.uses or { }) do
		local step = use.step.source
		local stats = self.stepStats[step] or { uses = 0, damage = 0 }
		stats.uses = stats.uses + 1
		stats.damage = stats.damage + use.damage
		self.stepStats[step] = stats
	end
end

function RotationTabClass:GetStepRowValue(column, step)
	if step.header then
		return column == 1 and "^8" .. step.header or ""
	end
	local info = self.stepInfo[step]
	if column == 1 then
		local name = step.skill and step.skill.name or step.name or ""
		local prefix = info.parent and ("   "):rep(info.depth) .. "or " or info.number .. "  "
		return (self.stepErrors and self.stepErrors[step] and colorCodes.NEGATIVE or "^7") .. prefix .. name
	elseif column == 2 then
		return step.skill and "^7" .. (step.weaponSet or "") or ""
	end
	local total = self.stepStatsTotal
	local stats = self.stepStats and self.stepStats[step]
	if not total then
		return ""
	elseif column == 3 then
		return "^7" .. (stats and stats.uses or 0)
	end
	return "^7" .. s_format("%.0f%%", stats and total.damage > 0 and stats.damage / total.damage * 100 or 0)
end

function RotationTabClass:GetResultText()
	local result = self.results[self.rotation]
	if not self.rotation.enabled then
		return "^8Not calculated"
	elseif not result then
		return "^8Calculating..."
	elseif result.errors[1] then
		return colorCodes.NEGATIVE .. result.errors[1].message
	end
	local total = result.sustained
	local parts = s_format("hits %s, bleeding %s", formatNumSep(s_format("%d", total.hitDPS)), formatNumSep(s_format("%d", total.bleedDPS)))
	if total.poisonDPS > 0 then
		parts = parts .. ", poison " .. formatNumSep(s_format("%d", total.poisonDPS))
	end
	if total.igniteDPS > 0 then
		parts = parts .. ", ignite " .. formatNumSep(s_format("%d", total.igniteDPS))
	end
	local text = s_format("^7DPS: %s  ^8(%s)   ^7Loop: %.2f s", formatNumSep(s_format("%d", total.dps)), parts, total.time / total.loops)
	if total.loops > 1 then
		text = text .. (result.repeats and s_format("  ^8(repeats every %d loops)", total.loops) or s_format("  ^8(average of %d loops)", total.loops))
	end
	return text
end

-- Names the damage that is not in the result, the largest first
function RotationTabClass:GetNotCountedText()
	local result = self.rotation.enabled and self.results[self.rotation]
	local notCounted = result and result.notCounted or { }
	local names = { }
	for index = 1, m_min(#notCounted, 5) do
		local entry = notCounted[index]
		names[index] = (entry.kind == "Triggered" or entry.kind == "Totem") and entry.name or s_format("%s (%s)", entry.kind, entry.name)
	end
	if not names[1] then
		return ""
	end
	return colorCodes.WARNING .. "Not counted: ^7" .. t_concat(names, ", ") .. (#notCounted > #names and s_format(" and %d more", #notCounted - #names) or "")
end

function RotationTabClass:DrawNotCountedTooltip(viewPort)
	local control = self.controls.notCounted
	if main.popups[1] or not control:IsShown() or self:GetNotCountedText() == "" or not control:IsMouseInBounds() then
		return
	end
	local tooltip = self.notCountedTooltip
	tooltip:Clear()
	tooltip:AddLine(16, "^7Damage that is not part of the DPS")
	tooltip:AddLine(14, "^8With PoB's own DPS for each skill alone, not for this rotation.")
	tooltip:AddSeparator(10)
	for _, entry in ipairs(self.results[self.rotation].notCounted) do
		tooltip:AddLine(14, s_format("^7%s: %s  ^8%s", entry.kind, entry.name, formatNumSep(s_format("%d", entry.dps))))
	end
	local x, y = control:GetPos()
	local width, height = control:GetSize()
	SetDrawLayer(nil, 100)
	tooltip:Draw(x, y, width, height, viewPort)
	SetDrawLayer(nil, 0)
end

function RotationTabClass:AddUseTooltip(tooltip, use, total)
	tooltip:AddLine(16, "^7" .. use.name)
	tooltip:AddLine(14, s_format("^8%.2f s to %.2f s", use.start - total.from, use.finish - total.from))
	if use.waited > 0 then
		tooltip:AddLine(14, s_format("^8Waited %.2f s", use.waited))
	end
	if use.damage > 0 then
		tooltip:AddSeparator(10)
		tooltip:AddLine(14, "^7Hit: " .. formatNumSep(s_format("%d", use.hit)) .. (use.hits > 1 and s_format(use.hitDamage ~= use.hits and "  ^8(%g hits, damage of %g)" or "  ^8(%g hits)", use.hits, use.hitDamage) or ""))
		tooltip:AddLine(14, "^7Bleeding: " .. formatNumSep(s_format("%d", use.bleed)))
		if use.poison > 0 then
			tooltip:AddLine(14, "^7Poison: " .. formatNumSep(s_format("%d", use.poison)))
		end
		if use.ignite > 0 then
			tooltip:AddLine(14, "^7Ignite: " .. formatNumSep(s_format("%d", use.ignite)))
		end
		tooltip:AddLine(14, s_format("^7Share: %.1f%%", use.damage / total.damage * 100))
	end
	for _, counter in ipairs(use.step.source and self.rotation.counters or { }) do
		if use.counters[counter.name] then
			tooltip:AddLine(14, s_format("^7%s after it: %.1f", counter.name, use.counters[counter.name]))
		end
	end
	if use.effects[1] then
		tooltip:AddSeparator(10)
		tooltip:AddLine(14, "^7Active: " .. t_concat(use.effects, ", "))
	end
	local part = use.parts[1]
	if part then
		for name, value in pairsSortByKey(part.use.config) do
			if configByVar[name] then
				tooltip:AddLine(14, "^8" .. StripEscapes(configByVar[name].label) .. ": " .. (value == true and "yes" or value and tostring(value) or "no"))
			end
		end
		for line in (part.use.modifiers or ""):gmatch("[^\n]+") do
			tooltip:AddLine(14, "^8" .. line)
		end
	end
end

-- Adds every enabled rotation to the summary on the left
function RotationTabClass:AddDisplayStats(statBoxList)
	local build = self.build
	local isFirst = true
	for _, rotation in ipairs(self.rotations) do
		if rotation.enabled then
			if not isFirst or statBoxList[#statBoxList] and statBoxList[#statBoxList][1] then
				t_insert(statBoxList, { height = 6 })
			end
			isFirst = false
			local name = colorCodes.CURRENCY .. (#rotation.name > 24 and rotation.name:sub(1, 22) .. "..." or rotation.name) .. ":"
			local result = self.results[rotation]
			if not result then
				t_insert(statBoxList, { height = 16, name, "^8calculating" })
			elseif result.errors[1] then
				t_insert(statBoxList, { height = 16, name, colorCodes.NEGATIVE .. result.errors[1].message })
			else
				local total = result.sustained
				t_insert(statBoxList, { height = 16, name, build:FormatStat({ fmt = ".1f" }, total.dps) })
				t_insert(statBoxList, { height = 14, "^8Hits:", build:FormatStat({ fmt = ".1f" }, total.hitDPS) })
				t_insert(statBoxList, { height = 14, "^8Bleeding:", build:FormatStat({ fmt = ".1f" }, total.bleedDPS) })
				if total.poisonDPS > 0 then
					t_insert(statBoxList, { height = 14, "^8Poison:", build:FormatStat({ fmt = ".1f" }, total.poisonDPS) })
				end
				if total.igniteDPS > 0 then
					t_insert(statBoxList, { height = 14, "^8Ignite:", build:FormatStat({ fmt = ".1f" }, total.igniteDPS) })
				end
				t_insert(statBoxList, { height = 14, "^8Loop Time:", build:FormatStat({ fmt = ".2f" }, total.time / total.loops) .. " s" })
				if result.fight then
					t_insert(statBoxList, { height = 14, s_format("^8%g s Fight:", rotation.fightLength), build:FormatStat({ fmt = ".1f" }, result.fight.dps) })
				end
			end
		end
	end
	if not isFirst then
		t_insert(statBoxList, { height = 6 })
	end
end

-- Saving

function RotationTabClass:HasContent()
	return self.rotations[1] ~= nil
end

function RotationTabClass:Load(xml, fileName)
	self.rotations = { }
	local function getSkill(node)
		return node.attrib.skillId and { groupId = tonumber(node.attrib.group), skillId = node.attrib.skillId, name = node.attrib.skillName or node.attrib.skillId }
	end
	local function loadStep(node)
		local step = self:NewStep()
		step.skill = getSkill(node)
		step.name = node.attrib.name
		step.weaponSet = tonumber(node.attrib.weaponSet)
		step.uses = tonumber(node.attrib.uses) or 1
		step.holdTime = tonumber(node.attrib.holdTime)
		step.counter = tonumber(node.attrib.counter)
		step.needs = tonumber(node.attrib.needs)
		step.ifNotReady = node.attrib.ifNotReady
		for _, child in ipairs(node) do
			if child.elem == "Part" then
				step.parts[tonumber(child.attrib.index)] = true
			elseif child.elem == "Applies" then
				step.applies[tonumber(child.attrib.effect)] = true
			elseif child.elem == "Removes" then
				step.removes[tonumber(child.attrib.effect)] = true
			elseif child.elem == "Otherwise" then
				step.otherwise = loadStep(child)
			end
		end
		return step
	end
	for _, node in ipairs(xml) do
		if node.elem == "Rotation" then
			local rotation = {
				name = node.attrib.name or "", enabled = node.attrib.enabled == "true",
				fightLength = tonumber(node.attrib.fightLength), swapTime = tonumber(node.attrib.swapTime),
				start = { }, steps = { }, effects = { }, counters = { },
			}
			for _, child in ipairs(node) do
				if child.elem == "Effect" then
					local effect = {
						id = tonumber(child.attrib.id), name = child.attrib.name or "", duration = tonumber(child.attrib.duration),
						keepUp = child.attrib.keepUp == "true" or nil, onEnemy = child.attrib.onEnemy == "true" or nil, extraHits = tonumber(child.attrib.extraHits), extraHitDamage = tonumber(child.attrib.extraHitDamage), config = { }, groups = { },
					}
					local lines = { }
					for _, entry in ipairs(child) do
						if entry.elem == "Config" then
							t_insert(effect.config, { var = entry.attrib.name, value = entry.attrib.value == "true" or tonumber(entry.attrib.value) })
						elseif entry.elem == "SkillGroup" then
							t_insert(effect.groups, { skill = getSkill(entry) })
						elseif entry.elem == "Modifier" then
							t_insert(lines, entry.attrib.line)
						end
					end
					effect.modifiers = lines[1] and t_concat(lines, "\n")
					t_insert(rotation.effects, effect)
				elseif child.elem == "Counter" then
					local counter = {
						id = tonumber(child.attrib.id), name = child.attrib.name or "", maximum = tonumber(child.attrib.maximum) or 0,
						initial = tonumber(child.attrib.start), lifeCostPercent = tonumber(child.attrib.lifeCostPercent), gains = { },
					}
					for _, entry in ipairs(child) do
						if entry.elem == "Gain" then
							t_insert(counter.gains, { skill = getSkill(entry), amount = tonumber(entry.attrib.amount) or 0 })
						end
					end
					t_insert(rotation.counters, counter)
				elseif child.elem == "StartStep" then
					t_insert(rotation.start, loadStep(child))
				elseif child.elem == "Step" then
					t_insert(rotation.steps, loadStep(child))
				end
			end
			t_insert(self.rotations, rotation)
		end
	end
	self:ResetUndo()
end

-- Selecting needs the skills, which are loaded in any order
function RotationTabClass:PostLoad()
	self:SelectRotation(self.rotations[1])
end

function RotationTabClass:Save(xml)
	local function toString(value)
		return value ~= nil and tostring(value) or nil
	end
	local function addSkill(attrib, skill)
		attrib.group, attrib.skillId, attrib.skillName = toString(skill.groupId), skill.skillId, skill.name
		return attrib
	end
	local function saveStep(step, elem)
		local node = { elem = elem, attrib = {
			name = not step.skill and step.name or nil,
			weaponSet = toString(step.weaponSet),
			uses = toString(step.uses),
			holdTime = toString(step.holdTime),
			counter = toString(step.counter),
			needs = toString(step.needs),
			ifNotReady = step.ifNotReady,
		} }
		if step.skill then
			addSkill(node.attrib, step.skill)
		end
		for part in pairsSortByKey(step.parts) do
			t_insert(node, { elem = "Part", attrib = { index = tostring(part) } })
		end
		for id in pairsSortByKey(step.applies) do
			t_insert(node, { elem = "Applies", attrib = { effect = tostring(id) } })
		end
		for id in pairsSortByKey(step.removes) do
			t_insert(node, { elem = "Removes", attrib = { effect = tostring(id) } })
		end
		if step.otherwise then
			t_insert(node, saveStep(step.otherwise, "Otherwise"))
		end
		return node
	end
	for _, rotation in ipairs(self.rotations) do
		local node = { elem = "Rotation", attrib = {
			name = rotation.name, enabled = tostring(rotation.enabled == true), fightLength = toString(rotation.fightLength), swapTime = toString(rotation.swapTime),
		} }
		for _, effect in ipairs(rotation.effects) do
			local child = { elem = "Effect", attrib = {
				id = tostring(effect.id), name = effect.name, duration = toString(effect.duration), keepUp = toString(effect.keepUp), onEnemy = toString(effect.onEnemy), extraHits = toString(effect.extraHits), extraHitDamage = toString(effect.extraHitDamage),
			} }
			for _, entry in ipairs(effect.config) do
				t_insert(child, { elem = "Config", attrib = { name = entry.var, value = tostring(entry.value) } })
			end
			for _, entry in ipairs(effect.groups) do
				t_insert(child, { elem = "SkillGroup", attrib = addSkill({ }, entry.skill) })
			end
			for line in (effect.modifiers or ""):gmatch("[^\n]+") do
				t_insert(child, { elem = "Modifier", attrib = { line = line } })
			end
			t_insert(node, child)
		end
		for _, counter in ipairs(rotation.counters) do
			local child = { elem = "Counter", attrib = {
				id = tostring(counter.id), name = counter.name, maximum = tostring(counter.maximum), start = toString(counter.initial), lifeCostPercent = toString(counter.lifeCostPercent),
			} }
			for _, entry in ipairs(counter.gains) do
				t_insert(child, { elem = "Gain", attrib = addSkill({ amount = tostring(entry.amount) }, entry.skill) })
			end
			t_insert(node, child)
		end
		for _, step in ipairs(rotation.start) do
			t_insert(node, saveStep(step, "StartStep"))
		end
		for _, step in ipairs(rotation.steps) do
			t_insert(node, saveStep(step, "Step"))
		end
		t_insert(xml, node)
	end
end

function RotationTabClass:CreateUndoState()
	return {
		rotations = copyTable(self.rotations),
		selected = isValueInArray(self.rotations, self.rotation),
		selKind = self.selKind,
		selIndex = self.selKind and self.controls[self.selKind .. "List"].selIndex,
	}
end

function RotationTabClass:RestoreUndoState(state)
	self.rotations = copyTable(state.rotations)
	self:SelectRotation(self.rotations[state.selected or 1])
	if state.selKind and state.selIndex then
		local value = self.controls[state.selKind .. "List"].list[state.selIndex]
		if value and not value.header then
			self:Select(state.selKind, value)
		end
	end
	self.recalculate = true
end

function RotationTabClass:Draw(viewPort, inputEvents)
	self.x = viewPort.x
	self.y = viewPort.y
	self.width = viewPort.width
	self.height = viewPort.height

	-- The skills of the build may have changed since the last time
	if self.shownRevision ~= self.build.outputRevision then
		self.shownRevision = self.build.outputRevision
		if self.selKind then
			self:RefreshDetails()
		end
	end
	for _, event in ipairs(inputEvents) do
		if event.type == "KeyDown" and IsKeyDown("CTRL") then
			if event.key == "z" then
				self:Undo()
			elseif event.key == "y" then
				self:Redo()
			end
		end
	end
	self:ProcessControlsInput(inputEvents, viewPort)

	main:DrawBackground(viewPort)
	local total = self:GetShownTotal()
	if self.stepStatsTotal ~= total then
		self:RefreshStepStats()
	end
	self.controls.timeline:SetTotal(total)
	self:DrawControls(viewPort)
	self:DrawNotCountedTooltip(viewPort)
end
