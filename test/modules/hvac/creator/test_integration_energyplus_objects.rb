require_relative '../../../helpers/minitest_helper'

# Integration test: a steam system and a fault, declared in a creator spec, in EnergyPlus.
#
# OpenStudio cannot hold either, so the model holds a hot water equivalent of the steam system and
# carries the fault as a tag, and EnergyPlusObjects.apply writes both into the EnergyPlus input
# after forward translation. Nothing short of a run shows that this input is one EnergyPlus takes:
# a steam radiator whose design object the workspace dropped crashed EnergyPlus during sizing, and
# no check of the input said so.
#
# One model, a steam boiler serving an air handler's preheat coil, reheat coils and radiators, is
# run for a January week three ways: as the hot water equivalent the model is, as steam, and as
# steam with a thermostat that reads low. Runs EnergyPlus three times, a few seconds each.
class TestHVACCreatorIntegrationEnergyPlusObjects < Minitest::Test
  OUTPUT_DIR = "#{__dir__}/output/integration_energyplus_objects".freeze
  VARIABLES = ['Boiler NaturalGas Rate', 'Boiler Heating Rate', 'Boiler Steam Mass Flow Rate', 'Pump Electricity Rate',
               'Heating Coil Heating Rate', 'Baseboard Total Heating Rate', 'Zone Mean Air Temperature'].freeze

  def setup
    skip_unless_simulations_enabled
  end

  def test_steam_system_and_fault_run_in_energyplus
    model = build_model
    stand_in = simulate(model, 'stand_in', stand_ins: false, faults: false)
    steam = simulate(model, 'steam', faults: false)
    faulted = simulate(model, 'steam_faulted')

    # the model as it is: a hot water boiler, and no steam
    assert_operator(total(stand_in, 'Boiler NaturalGas Rate'), :>, 1.0e6)
    assert_equal(0.0, total(stand_in, 'Boiler Steam Mass Flow Rate'))

    # as steam: the same heat to the building within a tenth, from a boiler that makes steam, with
    # the condensate pump in place of the circulator
    assert_operator(total(steam, 'Boiler Steam Mass Flow Rate'), :>, 0.0)
    delivered = ->(run) { total(run, 'Heating Coil Heating Rate') + total(run, 'Baseboard Total Heating Rate') }
    assert_in_delta(1.0, delivered.call(steam) / delivered.call(stand_in), 0.1)
    assert_in_delta(1.0, total(steam, 'Boiler NaturalGas Rate') / total(stand_in, 'Boiler NaturalGas Rate'), 0.1)
    assert_operator(total(steam, 'Pump Electricity Rate'), :<, total(stand_in, 'Pump Electricity Rate'))
    assert_in_delta(mean(stand_in, 'Zone Mean Air Temperature'), mean(steam, 'Zone Mean Air Temperature'), 0.2)

    # a thermostat that reads 1.5 K low holds its zone warmer, and the others as they were
    core = ->(key) { key.include?('CORE') }
    assert_operator(mean(faulted, 'Zone Mean Air Temperature', &core) - mean(steam, 'Zone Mean Air Temperature', &core), :>, 0.5)
    perimeter = ->(key) { !key.include?('CORE') }
    assert_in_delta(mean(steam, 'Zone Mean Air Temperature', &perimeter), mean(faulted, 'Zone Mean Air Temperature', &perimeter), 0.3)
    assert_operator(total(faulted, 'Boiler NaturalGas Rate'), :>, total(steam, 'Boiler NaturalGas Rate'))
  end

  # A steam boiler, an air handler with a steam preheat coil and steam reheat, and steam radiators,
  # on the two story office, with a thermostat fault on its core zones.
  def build_model
    standard = Standard.build('90.1-2013')
    model = standard.safe_load_model("#{__dir__}/../../../os_stds_methods/models/basic_2_story_office_no_hvac_60WWR.osm")
    OpenstudioStandards::Weather.model_set_building_location(model, climate_zone: 'ASHRAE 169-2013-5A')
    zones = model.getThermalZones.select do |zone|
      OpenstudioStandards::ThermalZone.thermal_zone_heated?(zone) && OpenstudioStandards::ThermalZone.thermal_zone_cooled?(zone)
    end
    zones.each { |zone| zone.additionalProperties.setFeature('zone_group', zone.nameString.include?('Core') ? 'Core' : 'Perimeter') }
    zone_info = zones.map do |zone|
      { zone_name: zone.nameString, air_loop_name: 'AHU',
        air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctVAVReheat', vav: { min_flow_frac: 0.3, damper_action: 'Normal' },
                             reheat: { coil_info: { obj_type: 'CoilHeatingSteam', name: "#{zone.nameString} Reheat", plant_loop_name: 'Steam Loop' } } },
        zone_equipment: [{ obj_type: 'ZoneHVACBaseboardRadiantConvectiveSteam', name: "#{zone.nameString} Radiator", steam_loop_name: 'Steam Loop',
                           fraction_radiant: 0.3 }] }
    end
    spec = {
      plant_loop_info: [{ name: 'Steam Loop', fluid_type: 'Steam', design_info: { loop_type: 'Steam', supply_temp_f: 221.0 },
                          supply_branches: [[{ obj_type: 'BoilerSteam', name: 'Boiler', eff: 0.8, max_operating_pressure_psig: 10.0 }]] }],
      air_system_info: [{ name: 'AHU', design_info: { des_cool_sat_f: 55.0 },
                          supply_components: [{ obj_type: 'CoilHeatingSteam', name: 'AHU Preheat', plant_loop_name: 'Steam Loop' },
                                              { obj_type: 'CoilCoolingDXSingleSpeed', name: 'AHU DX' },
                                              { obj_type: 'FanVariableVolume', name: 'AHU Fan', pressure_rise_inh2o: 4.0 }],
                          controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }],
      zone_info: zone_info,
      fault_info: [{ fault_id: 'F-01', fault_type: 'FaultModel:ThermostatOffset', zone_group: 'Core', temperature_offset_k: -1.5 }]
    }
    OpenstudioStandards::HVAC.apply_hvac(model, spec, strict: true)

    period = model.getRunPeriod
    period.setBeginMonth(1)
    period.setBeginDayOfMonth(8)
    period.setEndMonth(1)
    period.setEndDayOfMonth(14)
    VARIABLES.each do |name|
      variable = OpenStudio::Model::OutputVariable.new(name, model)
      variable.setReportingFrequency('Hourly')
    end
    model
  end

  # Translate the model, write what it carries for EnergyPlus, run, and read the run period.
  #
  # @return [Hash{String => Hash{String => Array<Float>}}] variable => key => hourly values
  def simulate(model, name, options = {})
    run_dir = "#{OUTPUT_DIR}/#{name}"
    FileUtils.rm_rf(run_dir)
    FileUtils.mkdir_p(run_dir)
    workspace = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(model)
    OpenstudioStandards::HVAC::EnergyPlusObjects.apply(model, workspace, **options)
    idf_path = "#{run_dir}/in.idf"
    workspace.save(OpenStudio::Path.new(idf_path), true)

    weather = model.getWeatherFile.path.get.to_s
    assert(File.exist?(weather), "no weather file at #{weather}")
    ran = system(OpenStudio.getEnergyPlusExecutable.to_s, '-w', weather, '-d', run_dir, idf_path, out: File::NULL, err: File::NULL)
    ending = File.exist?("#{run_dir}/eplusout.end") ? File.read("#{run_dir}/eplusout.end") : 'no eplusout.end'
    assert(ran && ending.include?('Completed Successfully'), "#{name}: EnergyPlus did not complete: #{ending}; see #{run_dir}/eplusout.err")
    assert_match(/ 0 Severe Errors/, ending, name)
    read_run_period("#{run_dir}/eplusout.eso")
  end

  def read_run_period(path)
    lines = File.readlines(path, chomp: true)
    split = lines.index('End of Data Dictionary')
    ids = {}
    lines[0...split].each do |line|
      id, _count, key, variable = line.split(',', 4)
      ids[id] = [variable.sub(/ \[.*/, ''), key] if id.to_i > 6 && variable&.include?('!Hourly')
    end
    values = Hash.new { |hash, variable| hash[variable] = Hash.new { |keys, key| keys[key] = [] } }
    in_run_period = false
    lines[(split + 1)..].each do |line|
      fields = line.split(',')
      in_run_period = fields[1].to_s.upcase.include?('RUN PERIOD') if fields[0] == '1'
      variable, key = ids[fields[0]]
      values[variable][key] << fields[1].to_f if in_run_period && variable
    end
    values
  end

  # the sum over the run period and all keys of an hourly variable
  def total(run, variable)
    run.key?(variable) ? run[variable].values.flatten.sum : 0.0
  end

  # the mean over the run period of an hourly variable, over the keys the block takes
  def mean(run, variable)
    series = run[variable].select { |key, _| !block_given? || yield(key) }.values.flatten
    series.sum / series.size
  end
end
