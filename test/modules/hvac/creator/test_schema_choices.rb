require_relative '../../../helpers/minitest_helper'

# A key whose value is one of a fixed set of choices is an enum in the schema, so a mistyped value
# is a schema error rather than a build failure or, worse, a silent default. For the keys handed to
# an OpenStudio choice field the enum is the field's own list of choices.
class TestHVACCreatorSchemaChoices < Minitest::Test
  SCHEMA_PATH = File.expand_path('../../../../lib/openstudio-standards/hvac/hvac_creator_schema.json', __dir__)

  # Schema definition and key (nested keys by their path) => the OpenStudio object and field the
  # builder sets from it.
  OPENSTUDIO_FIELDS = {
    %w[airTerminalInfo chilled_beam beam_type] => ['OS:AirTerminal:SingleDuct:ConstantVolume:CooledBeam', 'Cooled Beam Type'],
    %w[airTerminalInfo inlet_mixer per_vent_rate_mode] => ['OS:AirTerminal:SingleDuct:InletSideMixer', 'Per Person Ventilation Rate Mode'],
    %w[boilerHWObj eff_curve_temp_eval_var] => ['OS:Boiler:HotWater', 'Efficiency Curve Temperature Evaluation Variable'],
    %w[boilerHWObj flow_mode] => ['OS:Boiler:HotWater', 'Boiler Flow Mode'],
    %w[chillerEIRObj flow_mode] => ['OS:Chiller:Electric:EIR', 'Chiller Flow Mode'],
    %w[chillerEIRObj condenser_type] => ['OS:Chiller:Electric:EIR', 'Condenser Type'],
    %w[coilDXSSObj condenser_type] => ['OS:Coil:Cooling:DX:SingleSpeed', 'Condenser Type'],
    %w[coilDXMultiSpeedObj condenser_type] => ['OS:Coil:Cooling:DX:MultiSpeed', 'Condenser Type'],
    %w[coilHeatDXMultiSpeedObj defrost strategy] => ['OS:Coil:Heating:DX:MultiSpeed', 'Defrost Strategy'],
    %w[coilHeatDXMultiSpeedObj defrost control] => ['OS:Coil:Heating:DX:MultiSpeed', 'Defrost Control'],
    %w[coolingTowerSSObj capacity_control] => ['OS:CoolingTower:SingleSpeed', 'Capacity Control'],
    %w[coolingTowerSSObj cell_control] => ['OS:CoolingTower:SingleSpeed', 'Cell Control'],
    %w[economizerControl heat_recovery_bypass_ctrl_type] => ['OS:Controller:OutdoorAir', 'Heat Recovery Bypass Control Type'],
    %w[emsEntry calling_managers calling_point] => ['OS:EnergyManagementSystem:ProgramCallingManager', 'EnergyPlus Model Calling Point'],
    %w[fluidCoolerSSObj performance_input_method] => ['OS:FluidCooler:SingleSpeed', 'Performance Input Method'],
    %w[fluidCoolerTSObj performance_input_method] => ['OS:FluidCooler:TwoSpeed', 'Performance Input Method'],
    %w[evapFluidCoolerObj performance_input_method] => ['OS:EvaporativeFluidCooler:SingleSpeed', 'Performance Input Method'],
    %w[highTempRadiantObj control_type] => ['OS:ZoneHVAC:HighTemperatureRadiant', 'Temperature Control Type'],
    %w[highTempRadiantObj heating_type] => ['OS:ZoneHVAC:HighTemperatureRadiant', 'Fuel Type'],
    %w[hxAirToAirObj frost_control_type] => ['OS:HeatExchanger:AirToAir:SensibleAndLatent', 'Frost Control Type'],
    %w[hxAirToAirObj hx_type] => ['OS:HeatExchanger:AirToAir:SensibleAndLatent', 'Heat Exchanger Type'],
    %w[idealAirLoadsObj cool_limit_type] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Cooling Limit'],
    %w[idealAirLoadsObj heat_limit_type] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Heating Limit'],
    %w[idealAirLoadsObj dcv_type] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Demand Controlled Ventilation Type'],
    %w[idealAirLoadsObj dehumid_limit_type] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Dehumidification Control Type'],
    %w[idealAirLoadsObj econo_ctrl_mthd] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Outdoor Air Economizer Type'],
    %w[idealAirLoadsObj heat_recovery_type] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Heat Recovery Type'],
    %w[idealAirLoadsObj humid_ctrl_type] => ['OS:ZoneHVAC:IdealLoadsAirSystem', 'Humidification Control Type'],
    %w[lowTempRadiantObj number_of_circuits] => ['OS:ZoneHVAC:LowTemperatureRadiant:VariableFlow', 'Number of Circuits'],
    %w[lowTempRadiantObj temperature_control_type] => ['OS:ZoneHVAC:LowTemperatureRadiant:VariableFlow', 'Temperature Control Type'],
    %w[ltreObj surface_type] => ['OS:ZoneHVAC:LowTemperatureRadiant:Electric', 'Radiant Surface Type'],
    %w[ltreObj temp_control_type] => ['OS:ZoneHVAC:LowTemperatureRadiant:Electric', 'Temperature Control Type'],
    %w[unitarySystemObj dehum_ctrl_type] => ['OS:AirLoopHVAC:UnitarySystem', 'Dehumidification Control Type'],
    %w[unitarySystemObj latent_ctrl] => ['OS:AirLoopHVAC:UnitarySystem', 'Latent Load Control'],
    %w[unitaryCBObj dehum_ctrl_type] => ['OS:AirLoopHVAC:UnitaryHeatCool:VAVChangeoverBypass', 'Dehumidification Control Type'],
    %w[vrfTerminalObj fan_placement] => ['OS:ZoneHVAC:TerminalUnit:VariableRefrigerantFlow', 'Supply Air Fan Placement'],
    %w[plantLoopDesignInfo coincident_sizing_factor_mode] => ['OS:Sizing:Plant', 'Coincident Sizing Factor Mode'],
    %w[spmScheduledObj ctrl_var] => ['OS:SetpointManager:Scheduled', 'Control Variable'],
    %w[spmWarmestTFObj strategy] => ['OS:SetpointManager:WarmestTemperatureFlow', 'Strategy'],
    %w[uhObj control_type] => ['OS:ZoneHVAC:UnitHeater', 'Fan Control Type'],
    %w[ventilationControl sys_oa_method] => ['OS:Controller:MechanicalVentilation', 'System Outdoor Air Method'],
    %w[vrfSystem condenser_type] => ['OS:AirConditioner:VariableRefrigerantFlow', 'Condenser Type'],
    %w[vrfSystem priority_control_type] => ['OS:AirConditioner:VariableRefrigerantFlow', 'Master Thermostat Priority Control Type'],
    %w[zoneHvac load_distribution] => ['OS:ZoneHVAC:EquipmentList', 'Load Distribution Scheme'],
    %w[zoneSizing clg_dsgn_airflow_method] => ['OS:Sizing:Zone', 'Cooling Design Air Flow Method'],
    %w[zoneSizing htg_dsgn_airflow_method] => ['OS:Sizing:Zone', 'Heating Design Air Flow Method'],
    %w[zoneSizing doas_control_strategy] => ['OS:Sizing:Zone', 'Dedicated Outdoor Air System Control Strategy']
  }.freeze

  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @factory = OpenstudioStandards::HVAC::ComponentFactory
    @defs = JSON.parse(File.read(SCHEMA_PATH))['$defs']
  end

  # The schema property at a definition and key path, descending through nested objects and arrays.
  def schema_property(definition, *path)
    path.reduce(@defs.fetch(definition)) do |node, key|
      node = node['items'] while node['items']
      node.fetch('properties').fetch(key)
    end
  end

  def openstudio_choices(object_name, field_name)
    object = @model.iddFile.getObject(object_name).get
    field = object.nonextensibleFields.find { |candidate| candidate.name == field_name }
    refute_nil(field, "#{object_name} has no field '#{field_name}'")
    field.keys.map(&:name)
  end

  def test_enums_are_the_choices_openstudio_offers
    OPENSTUDIO_FIELDS.each do |(definition, *path), (object_name, field_name)|
      enum = schema_property(definition, *path)['enum']
      refute_nil(enum, "#{definition}.#{path.join('.')} should be an enum")
      assert_equal(openstudio_choices(object_name, field_name).sort, enum.sort,
                   "#{definition}.#{path.join('.')} should list the choices of #{object_name} '#{field_name}'")
    end
  end

  # The choices a builder interprets itself are enums too, and the builder refuses anything else:
  # without the check an unknown value fell through to a default (an unknown heating fuel built an
  # electric coil).
  def test_builder_interpreted_choices_are_enums_and_are_refused_when_unknown
    assert_equal(%w[HotWater Condensing], schema_property('boilerHWObj', 'type')['enum'])
    assert_equal(%w[Cycling ConstantVolume], schema_property('ptacObj', 'fan_type')['enum'])
    assert_equal(%w[Cycling ConstantVolume], schema_property('pthpObj', 'fan_type')['enum'])
    assert_equal(schema_property('ptacObj', 'heating_type')['enum'], schema_property('uhObj', 'heating_type')['enum'])

    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'BoilerHotWater', name: 'B-1', type: 'Condensng' }, @ctx) }
    assert_match(/type 'Condensng' is not one of HotWater, Condensing/, error.message)
    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC', fan_type: 'Variable' }, @ctx) }
    assert_match(/fan_type 'Variable' is not one of Cycling, ConstantVolume/, error.message)
    error = assert_raises(ArgumentError) { @factory.build({ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC', heating_type: 'NaturalGass' }, @ctx) }
    assert_match(/heating_type 'NaturalGass' is not one of /, error.message)
  end

  def test_builder_interpreted_choices_still_build
    boiler = @factory.build({ obj_type: 'BoilerHotWater', name: 'B-1', type: 'Condensing' }, @ctx).to_BoilerHotWater.get
    assert_equal('EnteringBoiler', boiler.efficiencyCurveTemperatureEvaluationVariable.get)
    ptac = @factory.build({ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC', fan_type: 'ConstantVolume', heating_type: 'Gas' }, @ctx)
    ptac = ptac.to_ZoneHVACPackagedTerminalAirConditioner.get
    assert(ptac.supplyAirFan.to_FanConstantVolume.is_initialized)
    assert(ptac.heatingCoil.to_CoilHeatingGas.is_initialized)
    electric = @factory.build({ obj_type: 'ZoneHVACPackagedTerminalAirConditioner', name: 'PTAC 2' }, @ctx).to_ZoneHVACPackagedTerminalAirConditioner.get
    assert(electric.heatingCoil.to_CoilHeatingElectric.is_initialized, 'no heating_type and no loop means electric heat')
  end
end
