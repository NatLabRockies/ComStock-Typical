require_relative '../../helpers/minitest_helper'

# Outdoor air controls the DOE Ref templates give older systems: a fixed minimum damper whose
# outdoor air follows the VAV supply flow, and VAV terminals left at their 30% minimum where
# ventilation is occupant driven. Health care buildings (any air-change ventilated room) keep the
# modern controls. A newer template (set_hvac_template after an HVAC replacement)
# restores what the DOE Ref template changed. Packaged unit fans stay continuous on every template;
# a template that cycles them overrides air_loop_hvac_unitary_supply_fan_cycles?.
class TestLegacyOutdoorAirControls < Minitest::Test
  def setup
    @doe_ref = Standard.build('ComStock DOE Ref 1980-2004')
    @doe_ref_pre_1980 = Standard.build('ComStock DOE Ref Pre-1980')
    @std = Standard.build('ComStock 90.1-2013')
  end

  def build_zones(model, count)
    (0...count).map do |i|
      polygon = OpenStudio::Point3dVector.new
      [[0, 0], [0, 10], [10, 10], [10, 0]].each { |x, y| polygon << OpenStudio::Point3d.new(x + (i * 20), y, 0) }
      space = OpenStudio::Model::Space.fromFloorPrint(polygon, 3.0, model).get
      space.setName("Space #{i}")
      zone = OpenStudio::Model::ThermalZone.new(model)
      zone.setName("Zone #{i}")
      space.setThermalZone(zone)
      zone
    end
  end

  def set_outdoor_air(zone, per_person: 0.0, per_area: 0.0, ach: 0.0)
    space = zone.spaces.first
    dsoa = OpenStudio::Model::DesignSpecificationOutdoorAir.new(space.model)
    dsoa.setOutdoorAirMethod('Sum')
    dsoa.setOutdoorAirFlowperPerson(per_person)
    dsoa.setOutdoorAirFlowperFloorArea(per_area)
    dsoa.setOutdoorAirFlowAirChangesperHour(ach)
    space.setDesignSpecificationOutdoorAir(dsoa)
  end

  def controller_oa(air_loop)
    air_loop.airLoopHVACOutdoorAirSystem.get.getControllerOutdoorAir
  end

  def unitary_of(air_loop)
    air_loop.supplyComponents.map(&:to_AirLoopHVACUnitarySystem).find(&:is_initialized).get
  end

  def terminal_of(zone)
    zone.airLoopHVACTerminal.get.to_AirTerminalSingleDuctVAVReheat.get
  end

  def test_doe_ref_vav_outdoor_air_is_a_fixed_damper_fraction_and_a_newer_template_restores_it
    model = OpenStudio::Model::Model.new
    loop = OpenstudioStandards::HVAC.model_add_pvav(model, build_zones(model, 3), electric_reheat: true)
    assert_equal('FixedMinimum', controller_oa(loop).getMinimumLimitType)

    @doe_ref.air_loop_hvac_apply_minimum_outdoor_air_control(loop)
    assert_equal('ProportionalMinimum', controller_oa(loop).getMinimumLimitType)
    assert_equal(model.alwaysOffDiscreteSchedule, controller_oa(loop).controllerMechanicalVentilation.availabilitySchedule)

    @std.air_loop_hvac_apply_minimum_outdoor_air_control(loop)
    assert_equal('FixedMinimum', controller_oa(loop).getMinimumLimitType)
    assert_equal(model.alwaysOnDiscreteSchedule, controller_oa(loop).controllerMechanicalVentilation.availabilitySchedule)
  end

  def test_single_zone_systems_keep_their_outdoor_air_control
    model = OpenStudio::Model::Model.new
    loop = OpenstudioStandards::HVAC.model_add_psz_ac(model, build_zones(model, 1)).first
    @doe_ref_pre_1980.air_loop_hvac_apply_minimum_outdoor_air_control(loop)
    assert_equal('FixedMinimum', controller_oa(loop).getMinimumLimitType)
    assert_equal(model.alwaysOnDiscreteSchedule, controller_oa(loop).controllerMechanicalVentilation.availabilitySchedule)
  end

  def test_doe_ref_packaged_fans_stay_continuous
    model = OpenStudio::Model::Model.new
    loop = OpenstudioStandards::HVAC.model_add_psz_ac(model, build_zones(model, 1)).first
    unitary = unitary_of(loop)
    continuous = unitary.supplyAirFanOperatingModeSchedule.get
    refute_equal(model.alwaysOffDiscreteSchedule, continuous)

    [@doe_ref, @doe_ref_pre_1980].each do |std|
      refute(std.air_loop_hvac_unitary_supply_fan_cycles?(loop))
      std.air_loop_hvac_apply_unitary_supply_fan_operating_mode(loop)
      assert_equal(continuous, unitary.supplyAirFanOperatingModeSchedule.get)
      refute(unitary.additionalProperties.hasFeature('continuous_fan_operating_mode_schedule'))
    end
  end

  def test_a_cycling_template_records_the_continuous_schedule_and_a_newer_template_restores_it
    model = OpenStudio::Model::Model.new
    loop = OpenstudioStandards::HVAC.model_add_psz_ac(model, build_zones(model, 1)).first
    unitary = unitary_of(loop)
    continuous = unitary.supplyAirFanOperatingModeSchedule.get
    cycling = Standard.build('ComStock DOE Ref 1980-2004')
    cycling.define_singleton_method(:air_loop_hvac_unitary_supply_fan_cycles?) { |_air_loop_hvac| true }

    cycling.air_loop_hvac_apply_unitary_supply_fan_operating_mode(loop)
    assert_equal(model.alwaysOffDiscreteSchedule, unitary.supplyAirFanOperatingModeSchedule.get)
    assert(unitary.additionalProperties.hasFeature('continuous_fan_operating_mode_schedule'))

    # applying the cycling template again keeps the recorded continuous schedule
    cycling.air_loop_hvac_apply_unitary_supply_fan_operating_mode(loop)
    assert_equal(continuous.name.to_s, unitary.additionalProperties.getFeatureAsString('continuous_fan_operating_mode_schedule').get)

    @std.air_loop_hvac_apply_unitary_supply_fan_operating_mode(loop)
    assert_equal(continuous, unitary.supplyAirFanOperatingModeSchedule.get)
    refute(unitary.additionalProperties.hasFeature('continuous_fan_operating_mode_schedule'))
  end

  def test_a_newer_template_leaves_untagged_cycling_fans_alone
    model = OpenStudio::Model::Model.new
    loop = OpenstudioStandards::HVAC.model_add_psz_ac(model, build_zones(model, 1), fan_type: 'Cycling').first
    @std.air_loop_hvac_apply_unitary_supply_fan_operating_mode(loop)
    assert_equal(model.alwaysOffDiscreteSchedule, unitary_of(loop).supplyAirFanOperatingModeSchedule.get)
  end

  def test_doe_ref_terminals_keep_their_minimum_where_ventilation_is_occupant_driven
    model = OpenStudio::Model::Model.new
    zones = build_zones(model, 2)
    set_outdoor_air(zones[0], per_person: 0.00708) # classroom: per person only
    set_outdoor_air(zones[1], per_area: 0.0071)    # laboratory: floor area only (1.4 cfm/ft2)
    zones[0].spaces.first.setPeoplePerFloorArea(0.538) # 50 ppl/1000 ft2: 0.38 m3/s of outdoor air
    loop = OpenstudioStandards::HVAC.model_add_pvav(model, zones, electric_reheat: true)
    zones.each { |zone| terminal_of(zone).setMaximumAirFlowRate(1.0) }
    before = terminal_of(zones[0]).constantMinimumAirFlowFraction.get

    refute(@doe_ref.model_air_change_ventilated?(model))
    refute(@doe_ref.air_loop_hvac_vav_terminal_minimum_covers_zone_outdoor_air?(loop, zones[0]))
    assert(@doe_ref.air_loop_hvac_vav_terminal_minimum_covers_zone_outdoor_air?(loop, zones[1]))

    assert_equal(1, @doe_ref.air_loop_hvac_apply_vav_terminal_minimum_outdoor_air(loop))
    assert_in_delta(before, terminal_of(zones[0]).constantMinimumAirFlowFraction.get, 1e-9)
    assert_in_delta(0.71, terminal_of(zones[1]).constantMinimumAirFlowFraction.get, 1e-6)

    # a newer template raises the occupant-driven zone too
    assert_equal(1, @std.air_loop_hvac_apply_vav_terminal_minimum_outdoor_air(loop))
    assert_operator(terminal_of(zones[0]).constantMinimumAirFlowFraction.get, :>, before)
  end

  # A building with any air-change ventilated (ASHRAE 170) room is a health care facility: every
  # multizone VAV loop in it keeps FixedMinimum under the DOE Ref templates, including a loop that
  # serves no such room, and every terminal is raised to its zone outdoor air.
  def test_doe_ref_health_care_buildings_keep_fixed_minimum_outdoor_air_on_every_loop
    model = OpenStudio::Model::Model.new
    zones = build_zones(model, 4)
    set_outdoor_air(zones[0], ach: 2.0)              # patient room
    set_outdoor_air(zones[1], per_person: 0.00944)   # nurses station: 20 cfm/person
    set_outdoor_air(zones[2], per_person: 0.00944)   # nurses station on a loop of its own
    set_outdoor_air(zones[3], per_person: 0.00944)
    zones[1..3].each { |zone| zone.spaces.first.setPeoplePerFloorArea(0.0769) } # 7.14 ppl/1000 ft2
    patient_loop = OpenstudioStandards::HVAC.model_add_pvav(model, zones[0..1], electric_reheat: true)
    nurse_loop = OpenstudioStandards::HVAC.model_add_pvav(model, zones[2..3], electric_reheat: true)
    zones.each { |zone| terminal_of(zone).setMaximumAirFlowRate(1.0) }

    assert(@doe_ref.thermal_zone_air_change_ventilated?(zones[0]))
    refute(@doe_ref.thermal_zone_air_change_ventilated?(zones[2]))
    assert(@doe_ref.model_air_change_ventilated?(model))
    [[@doe_ref, patient_loop], [@doe_ref_pre_1980, nurse_loop]].each do |std, loop|
      assert_equal('FixedMinimum', std.air_loop_hvac_minimum_outdoor_air_limit_type(loop))
      std.air_loop_hvac_apply_minimum_outdoor_air_control(loop)
      assert_equal('FixedMinimum', controller_oa(loop).getMinimumLimitType)
      assert_equal(model.alwaysOnDiscreteSchedule, controller_oa(loop).controllerMechanicalVentilation.availabilitySchedule)
      loop.thermalZones.each { |zone| assert(std.air_loop_hvac_vav_terminal_minimum_covers_zone_outdoor_air?(loop, zone)) }
    end

    # the same nurses station loop in a building with no air-change room is proportional
    other = OpenStudio::Model::Model.new
    other_zones = build_zones(other, 2)
    other_zones.each do |zone|
      set_outdoor_air(zone, per_person: 0.00944)
      zone.spaces.first.setPeoplePerFloorArea(0.0769)
    end
    other_loop = OpenstudioStandards::HVAC.model_add_pvav(other, other_zones, electric_reheat: true)
    assert_equal('ProportionalMinimum', @doe_ref.air_loop_hvac_minimum_outdoor_air_limit_type(other_loop))
  end

  # The DOE Ref and 90.1-2004 templates carry the R3 prototype rates: classrooms at ASHRAE 62-1999's
  # 8 L/s (16.95 cfm) per person and the prototype school's 23.22 (DOE Ref) or 25 (90.1-2004)
  # ppl/1000 ft2.
  def test_doe_ref_and_90_1_2004_classrooms_carry_the_r3_prototype_rates
    root = File.join(File.dirname(__FILE__), '../../../lib/openstudio-standards')
    vent = JSON.parse(File.read(File.join(root, 'ventilation/data/ventilation_space_type_data.json')), symbolize_names: true)[:classroom_lecture_training_ventilation]
    occ = JSON.parse(File.read(File.join(root, 'occupancy/data/typical_space_type_occupancy.json')), symbolize_names: true)[:classroom_lecture_training_ventilation]
    { 'ComStock DOE Ref Pre-1980' => 23.22, 'DOE Ref Pre-1980' => 23.22, 'ComStock DOE Ref 1980-2004' => 23.22,
      'DOE Ref 1980-2004' => 23.22, 'ComStock 90.1-2004' => 25.0, '90.1-2004' => 25.0 }.each do |template, density|
      entry = OpenstudioStandards::Ventilation.template_entry(vent, template)
      assert_in_delta(16.95, entry[:ventilation_per_person], 1e-9, template)
      assert_in_delta(0.0, entry[:ventilation_per_area], 1e-9, template)
      assert_match(%r{ASHRAE 62-1999 Table 2 rate in SI \(8 L/s per person}, entry[:source], template)
      assert_in_delta(density, OpenstudioStandards::Ventilation.template_entry(occ, template)[:occupancy_per_area], 1e-9, template)
    end
  end
end
