require_relative '../../../helpers/minitest_helper'

# A value or connection OpenStudio refuses fails the build: every creator setter and connection
# call goes through CheckedSetters#checked, which raises naming the object, the call and the value.
class TestHVACCreatorCheckedSetters < Minitest::Test
  HVAC_DIR = File.expand_path('../../../../lib/openstudio-standards/hvac', __dir__)

  # A checked setter or connection call, including a dynamic one through public_send or send. The
  # receiver may nest calls two deep, as in checked(Factory.build(Factory.symbolize(raw), context)).
  CHECKED_CALL = /(?:CheckedSetters\.)?checked\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\.(?:(?:set|add)[A-Z]\w*|public_send|send)\(/.freeze

  # A setter (obj.setX) or connection (obj.addX) call whose result is dropped, plain or through the
  # safe navigation operator. setName is exempt: it returns the name applied, never false.
  BARE_SETTER = /\b[\w@]+(?:&?\.\w+|\([^()]*\))*&?\.(?:set(?!Name\b)|add)[A-Z]\w*\(/.freeze
  BARE_DYNAMIC = /\b[\w@]+(?:&?\.\w+|\([^()]*\))*&?\.(?:public_send|send)\(\s*(?:\w*setter\b|["':]set)/.freeze

  def setup
    @model = OpenStudio::Model::Model.new
    @ctx = OpenstudioStandards::HVAC::BuildContext.new(@model)
    @hvac = OpenstudioStandards::HVAC
  end

  # The creator's own files, and the builder half (module ComponentFactory onward) of each
  # component file; the query methods above it are not part of the creator.
  def creator_lines
    files = Dir[File.join(HVAC_DIR, 'creator', '*.rb')].reject { |f| f.end_with?('checked_setters.rb') }
    lines = files.flat_map { |f| File.readlines(f).each_with_index.map { |line, i| ["#{File.basename(f)}:#{i + 1}", line] } }
    Dir[File.join(HVAC_DIR, 'components', '*.rb')].each do |f|
      in_factory = false
      File.readlines(f).each_with_index do |line, i|
        in_factory ||= line =~ /^\s*module ComponentFactory\b/
        lines << ["#{File.basename(f)}:#{i + 1}", line] if in_factory
      end
    end
    lines.reject { |_, line| line =~ /^\s*#/ }
  end

  def test_every_creator_setter_is_checked
    lines = creator_lines
    assert_operator(lines.size, :>, 1000, "found no creator source under #{HVAC_DIR}")
    unchecked = lines.filter_map do |where, line|
      rest = line.gsub(CHECKED_CALL, '')
      "#{where}: #{line.strip}" if rest =~ BARE_SETTER || rest =~ BARE_DYNAMIC
    end
    assert_empty(unchecked, "setter or connection calls whose refusal would be dropped; wrap each in checked(...):\n#{unchecked.join("\n")}")
  end

  # The scan itself: it must flag a dropped result in each form the builders use, and pass the
  # forms that check it.
  def test_scan_patterns_find_unchecked_calls
    bare = ['boiler.setNominalThermalEfficiency(0.8)', "loop.sizingPlant.setLoopType('Heating')",
            'context.zone(name).setReturnPlenum(plenum)', 'sizing.public_send(setter, value)',
            'curve.send("setCoefficient#{i}", c)', 'if plenum && !zone.setReturnPlenum(z)',
            'fan&.setPressureRise(pressure)', 'loop.addDemandBranchForComponent(coil)',
            'ComponentFactory.build(entry, context).addToNode(node)']
    handled = ['checked(boiler).setNominalThermalEfficiency(0.8)', "checked(sizing, 'design_info.x').public_send(setter, value)",
               "fan.setName('SF')", "CheckedSetters.checked(properties).setFeature('a', 1)",
               "checked(zone, 'air_path.return_plenum', hint: on_loop).setReturnPlenum(context.zone(name))",
               'checked(ComponentFactory.build(ComponentFactory.symbolize(raw), context)).addToNode(node)']
    flagged = lambda do |line|
      rest = line.gsub(CHECKED_CALL, '')
      rest =~ BARE_SETTER || rest =~ BARE_DYNAMIC
    end
    bare.each { |line| assert(flagged.call(line), "not flagged: #{line}") }
    handled.each { |line| refute(flagged.call(line), "flagged: #{line}") }
  end

  def test_rejected_value_raises_naming_object_setter_and_value
    boiler = OpenStudio::Model::BoilerHotWater.new(@model)
    boiler.setName('Boiler 1')
    error = assert_raises(ArgumentError) { @hvac::CheckedSetters.checked(boiler).setFuelType('Bogus') }
    assert_match(/"Bogus"/, error.message)
    assert_match(/BoilerHotWater 'Boiler 1'/, error.message)
    assert_match(/setFuelType/, error.message)
  end

  def test_accepted_value_passes_through
    boiler = OpenStudio::Model::BoilerHotWater.new(@model)
    assert(@hvac::CheckedSetters.checked(boiler).setNominalThermalEfficiency(0.9))
    assert_in_delta(0.9, boiler.nominalThermalEfficiency, 1e-9)
  end

  def test_name_and_void_results_are_not_rejections
    boiler = OpenStudio::Model::BoilerHotWater.new(@model)
    result = @hvac::CheckedSetters.checked(boiler).setName('Renamed')
    assert_equal('Renamed', result.get)
    void_setter = Class.new { def setFlag(_value) = nil }.new
    assert_nil(@hvac::CheckedSetters.checked(void_setter).setFlag(true))
  end

  def test_dynamic_call_names_the_setter_and_spec_key
    fan = OpenStudio::Model::FanConstantVolume.new(@model)
    error = assert_raises(ArgumentError) do
      @hvac::CheckedSetters.checked(fan, 'motor_eff').public_send(:setMotorEfficiency, 1.5)
    end
    assert_match(/1\.5 for FanConstantVolume/, error.message)
    assert_match(/setMotorEfficiency/, error.message)
    assert_match(/spec key 'motor_eff'/, error.message)
  end

  def test_rejected_schedule_hints_at_type_limits
    controller = OpenStudio::Model::ControllerOutdoorAir.new(@model)
    schedule = OpenstudioStandards::Schedules.create_constant_schedule_ruleset(@model, 0.5, name: 'Stuck Damper', schedule_type_limit: 'Dimensionless')
    error = assert_raises(ArgumentError) do
      @hvac::CheckedSetters.checked(controller).setMinimumFractionofOutdoorAirSchedule(schedule)
    end
    assert_match(/ScheduleRuleset 'Stuck Damper'/, error.message)
    assert_match(/type limits/, error.message)
  end

  # A component spec value OpenStudio refuses fails the build rather than leaving the default.
  def test_component_spec_value_rejected_by_openstudio_raises
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'BoilerHotWater', name: 'Boiler 1', eff: -0.8 }, @ctx)
    end
    assert_match(/setNominalThermalEfficiency/, error.message)

    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'FanConstantVolume', name: 'SF', motor_eff: 1.5 }, @ctx)
    end
    assert_match(/setMotorEfficiency/, error.message)
  end

  # Water cooled and water source are set by connecting to a condenser loop, which OpenStudio
  # requires before it accepts them; the builders leave them to that connection.
  def test_water_cooled_chiller_and_water_source_heat_pump_come_from_the_condenser_loop
    condenser = OpenStudio::Model::PlantLoop.new(@model)
    condenser.setName('CW')
    @ctx.register_plant_loop('CW', condenser)
    chiller = @hvac::ComponentFactory.build({ obj_type: 'ChillerElectricEIR', condenser_type: 'WaterCooled', condenser_loop_name: 'CW' }, @ctx)
    assert_equal('WaterCooled', chiller.to_ChillerElectricEIR.get.condenserType)
    heat_pump = @hvac::ComponentFactory.build({ obj_type: 'HeatPumpPlantLoopEIRCooling', condenser_type: 'WaterSource', condenser_loop_name: 'CW' }, @ctx)
    assert_equal('WaterSource', heat_pump.to_HeatPumpPlantLoopEIRCooling.get.condenserType)
    air_cooled = @hvac::ComponentFactory.build({ obj_type: 'ChillerElectricEIR', condenser_type: 'EvaporativelyCooled' }, @ctx)
    assert_equal('EvaporativelyCooled', air_cooled.to_ChillerElectricEIR.get.condenserType)
  end
  
  def test_water_cooled_chiller_without_condenser_loop_raises
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'ChillerElectricEIR', name: 'CH-1', condenser_type: 'WaterCooled' }, @ctx)
    end
    assert_match(/condenser_loop_name/, error.message)
  end
  
  # OpenStudio returns false from setBody for a body ending in a newline, though it sets every line.
  def test_ems_program_body_with_trailing_newline_builds
    program = @hvac::EmsBuilder.build_program({ name: 'P', body: "SET A = 1\nSET B = 2\n" }, @ctx)
    assert_equal(["SET A = 1\n", "SET B = 2\n"], program.lines.to_a)
  end
  # The proxy is for calls whose false result means a refusal; a false from anything else does not.
  def test_only_setter_and_connection_calls_go_through_the_proxy
    boiler = OpenStudio::Model::BoilerHotWater.new(@model)
    error = assert_raises(NoMethodError) { @hvac::CheckedSetters.checked(boiler).isNominalCapacityAutosized }
    assert_match(/isNominalCapacityAutosized/, error.message)
  end

  # OpenStudio raises on an argument of the wrong type without naming the object or the setter.
  def test_wrong_argument_type_is_reported_like_a_refusal
    boiler = OpenStudio::Model::BoilerHotWater.new(@model)
    boiler.setName('Boiler 1')
    error = assert_raises(ArgumentError) do
      @hvac::CheckedSetters.checked(boiler, 'eff').setNominalThermalEfficiency('high')
    end
    assert_match(/OpenStudio rejected "high" for BoilerHotWater 'Boiler 1' setNominalThermalEfficiency \(spec key 'eff'\)/, error.message)
  end

  def test_hint_is_appended_to_the_refusal
    zone = OpenStudio::Model::ThermalZone.new(@model)
    plenum = OpenStudio::Model::ThermalZone.new(@model)
    error = assert_raises(ArgumentError) do
      @hvac::CheckedSetters.checked(zone, 'air_path.return_plenum', hint: 'the zone must be on an air loop').setReturnPlenum(plenum)
    end
    assert_match(/spec key 'air_path\.return_plenum'\); the zone must be on an air loop/, error.message)
  end

  # A connection OpenStudio refuses leaves the component off the loop it names.
  def test_refused_connection_raises
    loop = OpenStudio::Model::PlantLoop.new(@model)
    loop.setName('HW')
    @ctx.register_plant_loop('HW', loop)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'CoilHeatingElectric', name: 'Reheat', plant_loop_name: 'HW' }, @ctx)
    end
    assert_match(/PlantLoop 'HW' addDemandBranchForComponent \(spec key 'plant_loop_name'\)/, error.message)
  end

  # Connecting a chiller to a condenser loop makes it water cooled whatever its spec says, so a
  # spec that says otherwise is refused rather than overridden.
  def test_condenser_type_that_disagrees_with_the_condenser_loop_raises
    condenser = OpenStudio::Model::PlantLoop.new(@model)
    condenser.setName('CW')
    @ctx.register_plant_loop('CW', condenser)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'ChillerElectricEIR', name: 'CH-1', condenser_type: 'AirCooled', condenser_loop_name: 'CW' }, @ctx)
    end
    assert_match(/'AirCooled' cannot have a condenser_loop_name/, error.message)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'HeatPumpPlantLoopEIRHeating', name: 'HP-1', condenser_type: 'AirSource', condenser_loop_name: 'CW' }, @ctx)
    end
    assert_match(/'AirSource' cannot have a condenser_loop_name/, error.message)
  end

  # A named curve or control type the helper does not know was logged and skipped.
  def test_unrecognized_named_curve_or_control_type_raises
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'PumpVariableSpeed', name: 'P-1', vsd_control_type: 'Magic' }, @ctx)
    end
    assert_match(/vsd_control_type 'Magic'/, error.message)
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'FanVariableVolume', name: 'SF', curve_type: 'Magic' }, @ctx)
    end
    assert_match(/curve_type 'Magic'/, error.message)
  end

  def test_invalid_heat_exchanger_type_raises
    error = assert_raises(ArgumentError) do
      @hvac::ComponentFactory.build({ obj_type: 'HeatExchangerAirToAirSensibleAndLatent', name: 'HX', hx_type: 'Wheel' }, @ctx)
    end
    assert_match(/spec key 'hx_type'\); one of /, error.message)
  end
end
