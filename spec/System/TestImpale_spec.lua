describe("TestImpale", function()
	before_each(function()
		newBuild()
	end)

	local function recalculate()
		build.buildFlag = true
		build.configTab:BuildModList()
		runCallback("OnFrame")
	end

	local function setMods(mods)
		build.configTab.input.customMods = mods
		recalculate()
	end

	local function setConfig(var, value)
		build.configTab.input[var] = value
		recalculate()
	end

	local function equipBow(extraMods)
		build.itemsTab:CreateDisplayItemFromRaw([[
			New Item
			Crude Bow
			Quality: 0
			Implicits: 0
			]]..(extraMods or ""))
		build.itemsTab:AddDisplayItem()
		runCallback("OnFrame")
	end

	local function addGem(name)
		build.skillsTab:PasteSocketGroup(name.." 20/0  1\n")
		runCallback("OnFrame")
		return #build.skillsTab.socketGroupList
	end

	local function outputFor(group)
		build.mainSocketGroup = group
		recalculate()
		return build.calcsTab.mainOutput
	end

	local function near(expected, actual)
		assert.is_true(math.abs(expected - actual) <= math.max(math.abs(expected), 1) * 1e-6, ("expected %s, got %s"):format(expected, actual))
	end

	it("does not assume Impales without a skill that inflicts them", function()
		equipBow()
		local output = outputFor(addGem("Lightning Arrow"))
		assert.is_nil(output.ImpaleMagnitude)
		assert.is_nil(output.ImpaleExtractedDamage)
		assert.equals(0, build.calcsTab.mainEnv.enemyDB:Sum("BASE", nil, "Multiplier:ImpaleStacks"))
	end)

	it("stores 30% of the pre-mitigation physical hit of a spell", function()
		local group = addGem("Bonestorm")
		local output = outputFor(group)
		local effect = build.calcsTab.mainEnv.player.mainSkill.skillModList:More(nil, "ImpaleEffect")
		near(3, effect)
		near(1, output.ImpaleCount)
		near(output.PhysicalStoredCombinedAvg * 0.3 * 3, output.ImpaleMagnitude)
		assert.equals(20, output.ImpaleStacksMax)
		assert.is_nil(output.ImpaleExtractedDamage)
		local before = output.ImpaleMagnitude
		setMods("50% increased Impale Magnitude\n50% increased Magnitude of Impales inflicted with Spells\nYou can apply +5 Maximum Impales on targets")
		near(before * 2, build.calcsTab.mainOutput.ImpaleMagnitude)
		assert.equals(25, build.calcsTab.mainOutput.ImpaleStacksMax)
	end)

	it("adds the strongest Impale to attack hits before mitigation and without scaling it", function()
		equipBow()
		local bow = addGem("Lightning Arrow")
		local storm = addGem("Bonestorm")
		local magnitude = outputFor(storm).ImpaleMagnitude
		local output = outputFor(bow)
		near(magnitude, output.MainHand.ImpaleExtractedDamage)
		local function checkHit(extracted)
			local hand = build.calcsTab.mainOutput.MainHand
			near((hand.PhysicalStoredHitAvg + extracted) * hand.PhysicalEffMult, hand.PhysicalHitAverage)
			near((hand.PhysicalStoredCritAvg + extracted) * hand.PhysicalEffMult, hand.PhysicalCritAverage)
		end
		checkHit(magnitude)
		setMods("100% increased Attack Damage")
		near(magnitude, build.calcsTab.mainOutput.MainHand.ImpaleExtractedDamage)
		checkHit(magnitude)
		setMods("150% Surpassing chance to extract an additional Impale")
		near(magnitude * 2.5, build.calcsTab.mainOutput.MainHand.ImpaleExtractedDamage)
		setConfig("multiplierImpalesOnEnemy", 2)
		near(magnitude * 2, build.calcsTab.mainOutput.MainHand.ImpaleExtractedDamage)
		setConfig("multiplierImpalesOnEnemy", 0)
		near(0, build.calcsTab.mainOutput.MainHand.ImpaleExtractedDamage)
	end)

	it("uses the configured Impale damage", function()
		equipBow()
		local bow = addGem("Lightning Arrow")
		outputFor(bow)
		setConfig("impaleMagnitude", 1000)
		near(1000, build.calcsTab.mainOutput.MainHand.ImpaleExtractedDamage)
		assert.is_nil(build.calcsTab.mainOutput.ImpaleDPS)
		setConfig("conditionEnemyPoisoned", true)
		local output = build.calcsTab.mainOutput
		near(1000 * 0.2 * output.MainHand.PhysicalEffMult * output.MainHand.HitChance / 100, output.ImpaleExplosionDamage)
		assert.is_true(output.ImpaleDPS > 0)
	end)

	it("never Extracts with hits that Impale", function()
		equipBow("Hits with this Weapon Impale 5 times")
		local output = outputFor(addGem("Lightning Arrow"))
		near(5, output.MainHand.ImpaleCount)
		near(output.MainHand.PhysicalStoredCombinedAvg * 0.3, output.ImpaleMagnitude)
		setConfig("impaleMagnitude", 1000)
		assert.is_nil(build.calcsTab.mainOutput.MainHand.ImpaleExtractedDamage)
	end)

	it("only stores critical hits if only those Impale", function()
		local group = addGem("Spark")
		setMods("Critical Hits Impale\nAdds 100 to 100 Physical Damage to Spells")
		local output = outputFor(group)
		near(output.CritChance / 100, output.ImpaleCount)
		near(output.PhysicalStoredCritAvg * 0.3, output.ImpaleMagnitude)
	end)

	it("extracts Spectral Impales as Chaos damage with an explosion", function()
		equipBow()
		local bow = addGem("Lightning Arrow")
		addGem("Bonestorm")
		setMods("Impales inflicted are Spectral")
		local output = outputFor(bow)
		assert.is_true(output.MainHand.ChaosHitAverage > 0)
		near(output.MainHand.ImpaleExtractedDamage * output.MainHand.ChaosEffMult, output.MainHand.ChaosHitAverage)
		near(output.MainHand.ChaosHitAverage * 0.6 * output.MainHand.HitChance / 100, output.ImpaleExplosionDamage)
	end)

	it("scales modifiers by the Impales on the enemy", function()
		addGem("Bonestorm")
		setMods("2% increased Magnitude of Curses you inflict on targets per Impale on them up to 20%")
		local env = build.calcsTab.mainEnv
		assert.equals(20, env.player.mainSkill.skillModList:Sum("INC", env.player.mainSkill.skillCfg, "CurseEffect"))
		setConfig("multiplierImpalesOnEnemy", 3)
		env = build.calcsTab.mainEnv
		assert.equals(6, env.player.mainSkill.skillModList:Sum("INC", env.player.mainSkill.skillCfg, "CurseEffect"))
	end)

	it("offers the Impale count option when a skill Impales", function()
		outputFor(addGem("Bonestorm"))
		assert.is_truthy(build.calcsTab.mainEnv.modsUsed["ImpaleCount"])
	end)
end)
