-- Path of Building
--
-- Class: Rotation Timeline Control
-- Shows the skill uses, effects and ailments of a calculated rotation over time.
--
local ipairs = ipairs
local pairs = pairs
local t_insert = table.insert
local m_min = math.min
local m_max = math.max
local m_floor = math.floor
local s_format = string.format

local rowHeight = 20
local labelWidth = 130
local minPixelsPerSecond = 40

---@class RotationTimelineControl: Control, ControlHost
local RotationTimelineClass = newClass("RotationTimelineControl", "Control", "ControlHost")

---@param addUseTooltip fun(tooltip: Tooltip, use: table, total: table)
function RotationTimelineClass:RotationTimelineControl(anchor, rect, addUseTooltip)
	self:Control(anchor, rect)
	self:ControlHost()
	self.addUseTooltip = addUseTooltip
	self.tooltip = new("Tooltip"):Tooltip()
	self.rows = { }
	self.controls.scrollBarH = new("ScrollBarControl"):ScrollBarControl({ "BOTTOMLEFT", self, "BOTTOMLEFT" }, { labelWidth, -1, 0, 16 }, 100, "HORIZONTAL", true)
	self.controls.scrollBarH.width = function()
		return (self:GetSize()) - labelWidth - 18
	end
	self.controls.scrollBarV = new("ScrollBarControl"):ScrollBarControl({ "TOPRIGHT", self, "TOPRIGHT" }, { -1, 1, 16, 0 }, rowHeight * 2, "VERTICAL", true)
	self.controls.scrollBarV.height = function()
		local _, height = self:GetSize()
		return height - 2
	end
	return self
end

-- Turns the result of a rotation into rows of bars
function RotationTimelineClass:SetTotal(total)
	if self.total == total then
		return
	end
	self.total = total
	self.rows = { }
	if not total then
		return
	end
	local function addBar(row, start, finish, bar)
		bar = bar or { }
		bar.start = m_max(start, total.from) - total.from
		bar.finish = m_min(finish, total.to) - total.from
		if bar.finish > bar.start or finish == start then
			t_insert(row.bars, bar)
		end
	end
	local useRows, others = { }, { label = "Other", bars = { } }
	for _, use in ipairs(total.uses) do
		local row = others
		if use.weaponSet then
			useRows[use.weaponSet] = useRows[use.weaponSet] or { label = "Weapon Set " .. use.weaponSet, bars = { } }
			row = useRows[use.weaponSet]
		end
		addBar(row, use.start, use.finish, { use = use, label = use.name })
	end
	for set = 1, 3 do
		if useRows[set] then
			t_insert(self.rows, useRows[set])
		end
	end
	if others.bars[1] then
		t_insert(self.rows, others)
	end
	local effectRows = { }
	for _, interval in ipairs(total.effects) do
		if interval.finish > total.from and interval.start < total.to then
			local row = effectRows[interval.name]
			if not row then
				row = { label = interval.name, bars = { }, color = { 0.2, 0.45, 0.25 } }
				effectRows[interval.name] = row
				t_insert(self.rows, row)
			end
			addBar(row, interval.start, interval.finish)
		end
	end
	local ailmentRows = {
		{ kind = "bleed", label = "Bleeding", bars = { }, color = { 0.55, 0.15, 0.15 } },
		{ kind = "poison", label = "Poison", bars = { }, color = { 0.3, 0.45, 0.1 } },
		{ kind = "ignite", label = "Ignite", bars = { }, color = { 0.65, 0.35, 0.1 } },
	}
	local rowByKind = { }
	for _, row in ipairs(ailmentRows) do
		rowByKind[row.kind] = row
	end
	for _, group in ipairs(total.ailments) do
		for _, interval in ipairs(group.intervals) do
			if interval.finish > total.from and interval.start < total.to then
				addBar(rowByKind[group.kind], interval.start, interval.finish)
			end
		end
	end
	for _, row in ipairs(ailmentRows) do
		if row.bars[1] then
			t_insert(self.rows, row)
		end
	end
end

function RotationTimelineClass:IsMouseOver()
	return self:IsShown() and (self:IsMouseInBounds() or self:GetMouseOverControl())
end

function RotationTimelineClass:Draw(viewPort, noTooltip)
	local x, y = self:GetPos()
	local width, height = self:GetSize()
	SetDrawColor(0.5, 0.5, 0.5)
	DrawImage(nil, x, y, width, height)
	SetDrawColor(0.05, 0.05, 0.05)
	DrawImage(nil, x + 1, y + 1, width - 2, height - 2)
	local total = self.total
	if not total then
		return
	end

	local areaX, areaWidth = x + labelWidth, width - labelWidth - 20
	local scale = m_max(areaWidth / total.time, minPixelsPerSecond)
	local scrollBarH, scrollBarV = self.controls.scrollBarH, self.controls.scrollBarV
	scrollBarH:SetContentDimension(total.time * scale, areaWidth)
	local areaHeight = height - 4 - (scrollBarH.enabled and 18 or 0)
	scrollBarV:SetContentDimension((#self.rows + 1) * rowHeight, areaHeight)
	self:DrawControls(viewPort)

	SetViewport(x + 2, y + 2, labelWidth - 6, areaHeight)
	for index, row in ipairs(self.rows) do
		DrawString(2, index * rowHeight - scrollBarV.offset + 2, "LEFT", 14, "VAR", "^7" .. row.label)
	end
	SetViewport(areaX, y + 2, areaWidth, areaHeight)
	-- Seconds, at a distance that keeps the numbers apart
	local step = 1
	while step * scale < 40 do
		step = step * 2
	end
	for second = 0, m_floor(total.time), step do
		local lineX = second * scale - scrollBarH.offset
		SetDrawColor(0.25, 0.25, 0.25)
		DrawImage(nil, lineX, 0, 1, areaHeight)
		DrawString(lineX + 3, 2 - scrollBarV.offset, "LEFT", 12, "VAR", "^8" .. second .. " s")
	end
	local cursorX, cursorY = GetCursorPos()
	local mouseOver = not noTooltip and self:IsMouseInBounds() and cursorX >= areaX and cursorX < areaX + areaWidth and cursorY < y + 2 + areaHeight
	local hoverUse
	for index, row in ipairs(self.rows) do
		local rowY = index * rowHeight - scrollBarV.offset
		for _, bar in ipairs(row.bars) do
			local barX = bar.start * scale - scrollBarH.offset
			local barWidth = m_max((bar.finish - bar.start) * scale, 3)
			if barX + barWidth > 0 and barX < areaWidth then
				if bar.use then
					local hover = mouseOver and cursorX - areaX >= barX and cursorX - areaX < barX + barWidth and cursorY - y - 2 >= rowY and cursorY - y - 2 < rowY + rowHeight
					if hover then
						hoverUse = bar.use
					end
					SetDrawColor(hover and 1 or 0.6, hover and 1 or 0.6, hover and 1 or 0.6)
					DrawImage(nil, barX, rowY, barWidth, rowHeight - 2)
					if bar.use.hit > 0 then
						SetDrawColor(0.2, 0.3, 0.5)
					else
						SetDrawColor(0.2, 0.2, 0.2)
					end
					DrawImage(nil, barX + 1, rowY + 1, barWidth - 2, rowHeight - 4)
					local label = bar.label
					if DrawStringWidth(14, "VAR", label) > barWidth - 4 then
						-- Initials, such as BB for Bloodied Blade
						label = label:gsub("(%w)[%w']*%s*", "%1")
					end
					if DrawStringWidth(14, "VAR", label) <= barWidth - 2 then
						DrawString(barX + barWidth / 2, rowY + 2, "CENTER_X", 14, "VAR", "^7" .. label)
					end
				else
					SetDrawColor(unpack(row.color))
					DrawImage(nil, barX, rowY + 3, barWidth, rowHeight - 8)
				end
			end
		end
	end
	SetViewport()

	if hoverUse then
		SetDrawLayer(nil, 100)
		self.tooltip:Clear()
		self.addUseTooltip(self.tooltip, hoverUse, total)
		self.tooltip:Draw(cursorX, cursorY, 16, 16, viewPort)
		SetDrawLayer(nil, 0)
	end
end

function RotationTimelineClass:OnKeyDown(key)
	local mOverControl = self:GetMouseOverControl()
	if mOverControl and mOverControl.OnKeyDown then
		return mOverControl:OnKeyDown(key)
	end
end

function RotationTimelineClass:OnKeyUp(key)
	if self.controls.scrollBarV:IsScrollDownKey(key) then
		(IsKeyDown("SHIFT") and self.controls.scrollBarV or self.controls.scrollBarH):Scroll(1)
	elseif self.controls.scrollBarV:IsScrollUpKey(key) then
		(IsKeyDown("SHIFT") and self.controls.scrollBarV or self.controls.scrollBarH):Scroll(-1)
	end
end
