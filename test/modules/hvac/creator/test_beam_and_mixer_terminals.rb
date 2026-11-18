require_relative '../../../helpers/minitest_helper'

# The chilled beam and inlet-side mixer air terminals. Both were in the schema's list of terminal
# types and refused by the builder.
class TestHVACCreatorBeamAndMixerTerminals < Minitest::Test
  def setup
    @model = OpenStudio::Model::Model.new
    @hvac = OpenstudioStandards::HVAC
    ['Zone 1', 'Zone 2'].each { |name| OpenStudio::Model::ThermalZone.new(@model).setName(name) }
  end

  def systems
    { plant_loop_info: [
        { name: 'CHW Loop', design_info: { loop_type: 'Cooling', supply_temp_f: 57.0, temp_delta_r: 6.0 },
          supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'CHW Pump', pump_head_fth2o: 60.0 }],
          supply_branches: [[{ obj_type: 'ChillerElectricEIR', name: 'Chiller', cop: 5.5 }]],
          controls: [{ spm_type: 'Scheduled', spm_temp_f: 57.0 }] }
      ],
      air_system_info: [{ name: 'DOAS', supply_components: [{ obj_type: 'FanConstantVolume', name: 'DOAS Fan' }],
                          controls: [{ spm_type: 'Scheduled', spm_temp_f: 65.0 }] }] }
  end

  # Build one or more zone entries on the DOAS air loop, in strict mode: nothing may go unread.
  def build(*entries)
    @hvac.apply_hvac(@model, systems.merge(zone_info: entries), strict: true)
  end

  def beam_entry(beam, extra = {})
    { zone_name: 'Zone 1', air_loop_name: 'DOAS',
      air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctConstantVolumeChilledBeam', name: 'Zone 1 Beam',
                           chilled_beam: { chilled_water_loop_name: 'CHW Loop' }.merge(beam) }.merge(extra) }
  end

  def mixer_entry(zone_name, equipment, mixer = nil, extra = {})
    terminal = { air_terminal_type: 'AirTerminalSingleDuctInletSideMixer', name: "#{zone_name} Mixer" }.merge(extra)
    terminal[:inlet_mixer] = mixer if mixer
    { zone_name: zone_name, air_loop_name: 'DOAS', air_terminal_info: terminal, zone_equipment: equipment }
  end

  def ptac(name)
    { obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: name, no_ventilation: true }
  end

  def mixer(zone_name)
    @model.getAirTerminalSingleDuctInletSideMixerByName("#{zone_name} Mixer").get
  end

  # --- chilled beam ---

  def test_chilled_beam_takes_every_key_in_ip_units
    build(beam_entry({ beam_type: 'Active', supply_air_flow_cfm: 200.0, chw_flow_gpm: 2.0, num_beams: 3, beam_len_ft: 10.0,
                       ewt_f: 59.0, lwt_f: 63.0, induc_coeff: 2.0, coil_surf_area_ft2_per_ft: 18.0, pipe_diam_in: 0.57 },
                     { schedule_name: 'AlwaysOn' }))
    beam = @model.getAirTerminalSingleDuctConstantVolumeCooledBeamByName('Zone 1 Beam').get
    assert_equal('Active', beam.cooledBeamType)
    assert_in_delta(OpenStudio.convert(200.0, 'cfm', 'm^3/s').get, beam.supplyAirVolumetricFlowRate.get, 1e-6)
    assert_in_delta(OpenStudio.convert(2.0, 'gal/min', 'm^3/s').get, beam.maximumTotalChilledWaterVolumetricFlowRate.get, 1e-9)
    assert_equal(3, beam.numberofBeams.get)
    assert_in_delta(3.048, beam.beamLength.get, 1e-6)
    assert_in_delta(15.0, beam.designInletWaterTemperature, 1e-6)
    assert_in_delta(OpenStudio.convert(63.0, 'F', 'C').get, beam.designOutletWaterTemperature, 1e-6)
    assert_in_delta(2.0, beam.coefficientofInductionKin.get, 1e-9)
    coil = beam.coilCoolingCooledBeam.to_CoilCoolingCooledBeam.get
    assert_equal('Zone 1 Beam Coil', coil.name.get)
    assert_in_delta(18.0 * 0.3048, coil.coilSurfaceAreaperCoilLength, 1e-6)
    assert_in_delta(0.57 * 0.0254, coil.leavingPipeInsideDiameter, 1e-9)
  end

  def test_chilled_beam_is_on_its_air_loop_and_chilled_water_loop
    build(beam_entry({}))
    beam = @model.getAirTerminalSingleDuctConstantVolumeCooledBeamByName('Zone 1 Beam').get
    assert_equal('DOAS', beam.airLoopHVAC.get.name.get)
    assert_equal('DOAS', @model.getThermalZoneByName('Zone 1').get.airLoopHVACs.first.name.get)
    chilled_water = @model.getPlantLoopByName('CHW Loop').get
    assert(chilled_water.demandComponents.any? { |component| component.to_CoilCoolingCooledBeam.is_initialized })
    # what the spec leaves out is autosized
    assert(beam.isSupplyAirVolumetricFlowRateAutosized)
    assert(beam.isNumberofBeamsAutosized)
  end

  def test_chilled_beam_takes_si_units
    build(beam_entry({ supply_air_flow_m3s: 0.1, chw_flow_m3s: 0.0002, beam_len_m: 2.5, ewt_c: 15.0, lwt_c: 17.5,
                       coil_surf_area_m2_per_m: 5.4, pipe_diam_m: 0.0145 }))
    beam = @model.getAirTerminalSingleDuctConstantVolumeCooledBeamByName('Zone 1 Beam').get
    assert_in_delta(0.1, beam.supplyAirVolumetricFlowRate.get, 1e-9)
    assert_in_delta(0.0002, beam.maximumTotalChilledWaterVolumetricFlowRate.get, 1e-12)
    assert_in_delta(2.5, beam.beamLength.get, 1e-9)
    assert_in_delta(17.5, beam.designOutletWaterTemperature, 1e-9)
    coil = beam.coilCoolingCooledBeam.to_CoilCoolingCooledBeam.get
    assert_in_delta(5.4, coil.coilSurfaceAreaperCoilLength, 1e-9)
    assert_in_delta(0.0145, coil.leavingPipeInsideDiameter, 1e-9)
  end

  def test_chilled_beam_translates_to_energyplus
    build(beam_entry({ beam_type: 'Passive' }))
    workspace = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    beams = workspace.getObjectsByType('AirTerminal_SingleDuct_ConstantVolume_CooledBeam'.to_IddObjectType)
    assert_equal(1, beams.size)
    assert_equal('Passive', beams.first.getString(2).get)
  end

  def test_chilled_beam_has_no_maximum_airflow
    error = assert_raises(ArgumentError) { build(beam_entry({}, { max_airflow_cfm: 300.0 })) }
    assert_match(/'AirTerminalSingleDuctConstantVolumeChilledBeam' has no maximum air flow, so max_airflow cannot apply; give chilled_beam.supply_air_flow instead/, error.message)
  end

  def test_chilled_beam_needs_its_block
    entry = beam_entry({})
    entry[:air_terminal_info].delete(:chilled_beam)
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, systems.merge(zone_info: [entry])) }
    assert_match(/a chilled beam terminal requires chilled_beam, with its chilled_water_loop_name/, error.message)
  end

  def test_an_unknown_beam_type_is_refused
    error = assert_raises(ArgumentError) { @hvac.apply_hvac(@model, systems.merge(zone_info: [beam_entry({ beam_type: 'Activ' })])) }
    assert_match(/setCooledBeamType/, error.message)
    assert_match(/chilled_beam.beam_type/, error.message)
  end

  # --- inlet-side mixer ---

  def test_mixer_feeds_the_zones_unit
    build(mixer_entry('Zone 1', [ptac('Zone 1 PTAC')]))
    unit = @model.getZoneHVACPackagedTerminalAirConditionerByName('Zone 1 PTAC').get
    assert_equal('DOAS', mixer('Zone 1').airLoopHVAC.get.name.get)
    assert_equal(mixer('Zone 1').outletModelObject.get.handle, unit.inletNode.get.handle)
    equipment = @model.getThermalZoneByName('Zone 1').get.equipment.map { |object| object.name.get }
    assert_equal(['Zone 1 Mixer', 'Zone 1 PTAC'], equipment.sort)
  end

  def test_mixer_translates_to_energyplus_naming_its_unit
    build(mixer_entry('Zone 1', [ptac('Zone 1 PTAC')]))
    workspace = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(@model)
    mixers = workspace.getObjectsByType('AirTerminal_SingleDuct_Mixer'.to_IddObjectType)
    assert_equal(1, mixers.size)
    assert_equal('ZoneHVAC:PackagedTerminalAirConditioner', mixers.first.getString(1).get)
    assert_equal('Zone 1 PTAC', mixers.first.getString(2).get)
    assert_equal('InletSide', mixers.first.getString(6).get)
  end

  def test_mixer_takes_its_own_keys
    build(mixer_entry('Zone 1', [ptac('Zone 1 PTAC')], { per_vent_rate_mode: 'DesignOccupancy' }, { oa_ctrl: false }),
          mixer_entry('Zone 2', [ptac('Zone 2 PTAC')]))
    assert_equal('DesignOccupancy', mixer('Zone 1').perPersonVentilationRateMode)
    refute(mixer('Zone 1').controlForOutdoorAir)
    assert_equal('CurrentOccupancy', mixer('Zone 2').perPersonVentilationRateMode)
    assert(mixer('Zone 2').controlForOutdoorAir)
  end

  def test_mixer_feeds_the_named_unit_when_the_zone_has_two
    units = [ptac('First PTAC'), ptac('Second PTAC')]
    build(mixer_entry('Zone 1', units, { unit_name: 'Second PTAC' }))
    outlet = mixer('Zone 1').outletModelObject.get.handle
    assert_equal(outlet, @model.getZoneHVACPackagedTerminalAirConditionerByName('Second PTAC').get.inletNode.get.handle)
    refute_equal(outlet, @model.getZoneHVACPackagedTerminalAirConditionerByName('First PTAC').get.inletNode.get.handle)
  end

  def test_mixer_with_two_units_and_no_name_is_refused
    error = assert_raises(ArgumentError) { build(mixer_entry('Zone 1', [ptac('First PTAC'), ptac('Second PTAC')])) }
    assert_match(/the zone has 2 units a mixer can feed \(First PTAC, Second PTAC\); name one with inlet_mixer.unit_name/, error.message)
  end

  def test_mixer_with_no_unit_it_can_feed_is_refused
    baseboard = { obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: 'Baseboard' }
    error = assert_raises(ArgumentError) { build(mixer_entry('Zone 1', [baseboard])) }
    assert_match(/an inlet-side mixer feeds one zone unit in zone_equipment, of type ZoneHVACFourPipeFanCoil, .*: the zone has no unit a mixer can feed/, error.message)
  end

  def test_mixer_named_unit_must_be_one_it_can_feed
    error = assert_raises(ArgumentError) { build(mixer_entry('Zone 1', [ptac('Zone 1 PTAC')], { unit_name: 'Zone 1 Fan Coil' })) }
    assert_match(/inlet_mixer.unit_name 'Zone 1 Fan Coil' is not a zone unit a mixer can feed/, error.message)
  end

  def test_mixer_has_no_schedule_or_maximum_airflow
    error = assert_raises(ArgumentError) { build(mixer_entry('Zone 1', [ptac('Zone 1 PTAC')], nil, { schedule_name: 'AlwaysOn' })) }
    assert_match(/an inlet-side mixer has no availability schedule, so schedule_name 'AlwaysOn' cannot apply/, error.message)
    setup # a model without the loops the first build made: a strict build refuses a loop name that is taken
    error = assert_raises(ArgumentError) { build(mixer_entry('Zone 2', [ptac('Zone 2 PTAC')], nil, { max_airflow_cfm: 100.0 })) }
    assert_match(/'AirTerminalSingleDuctInletSideMixer' has no maximum air flow, so max_airflow cannot apply; size the zone unit it feeds instead/, error.message)
  end

  # --- schema ---

  def test_both_terminals_are_schema_valid
    spec = systems.merge(zone_info: [
                           beam_entry({ beam_type: 'Active', supply_air_flow_cfm: 200.0, num_beams: 3 }),
                           mixer_entry('Zone 2', [ptac('Zone 2 PTAC')], { unit_name: 'Zone 2 PTAC', per_vent_rate_mode: 'CurrentOccupancy' }, { oa_ctrl: true })
                         ])
    errors = @hvac::Validation.schema_errors(spec)
    skip('json_schemer is not installed') if errors.nil?

    assert_empty(errors)
    spec[:zone_info][0][:air_terminal_info][:chilled_beam][:beam_type] = 'Activ'
    assert_equal(1, @hvac::Validation.schema_errors(spec).size)
  end
end
