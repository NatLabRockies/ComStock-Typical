require_relative '../../../helpers/minitest_helper'

# A spec object's metadata: what it was written from, recorded on the model object and read by no
# builder.
class TestHVACCreatorMetadata < Minitest::Test
  HVAC = OpenstudioStandards::HVAC
  META = OpenstudioStandards::HVAC::Metadata

  def setup
    @model = OpenStudio::Model::Model.new
    %w[A B].each do |letter|
      zone = OpenStudio::Model::ThermalZone.new(@model)
      zone.setName("Zone #{letter}")
      zone.additionalProperties.setFeature('zone_group', 'Office')
      space = OpenStudio::Model::Space.new(@model)
      space.setThermalZone(zone)
      OpenStudio::Model::Surface.new([[0, 10, 0], [10, 10, 0], [10, 0, 0], [0, 0, 0]].map { |point| OpenStudio::Point3d.new(*point) }, @model).setSpace(space)
    end
  end

  def spec
    {
      metadata: { report: 'source.pdf', pages: [3, 4] },
      plant_loop_info: [{
        name: 'HW Loop', metadata: { tags: ['HWL'] },
        design_info: { loop_type: 'Heating', supply_temp_f: 180.0, temp_delta_r: 20.0 },
        supply_inlet_components: [{ obj_type: 'PumpVariableSpeed', name: 'P-1', metadata: { tags: ['P-1'], pages: [15] } }],
        supply_branches: [[{ obj_type: 'BoilerHotWater', name: 'Boiler 2', metadata: { tags: ['B-2'], pages: [14], row: { make: 'Acme', mbh: 500 } } }]],
        controls: [{ spm_type: 'Scheduled', spm_temp_f: 180.0 }]
      }],
      vrf_info: [{ name: 'VRF CU', metadata: { tags: ['CU-1'] } }],
      air_system_info: [{ name: 'AHU', metadata: { tags: %w[AHU-1 AHU-2] },
                          supply_components: [{ obj_type: 'CoilHeatingWater', name: 'AHU Coil', plant_loop_name: 'HW Loop', metadata: { tags: ['HC-1'] } },
                                              { obj_type: 'FanVariableVolume', name: 'AHU Fan', metadata: { tags: ['SF-1'] } }],
                          controls: [{ spm_type: 'Scheduled', spm_temp_f: 55.0 }] }],
      zone_info: [{ zone_name: 'Zone A', air_loop_name: 'AHU',
                    air_terminal_info: { air_terminal_type: 'AirTerminalSingleDuctVAVNoReheat', name: 'Box A', metadata: { tags: ['VAV-1'] } },
                    zone_equipment: [{ obj_type: 'ZoneHVACBaseboardConvectiveElectric', name: 'Rad A', metadata: { tags: ['R-1'] } }] }],
      fault_info: [{ fault_id: 'F-01', fault_type: 'FaultModel:Fouling:Boiler', target_name: 'Boiler 2', fouling_factor: 0.9,
                     metadata: { finding: 'scale on the tubes', pages: [22] } }]
    }
  end

  def test_metadata_is_recorded_on_the_object_it_describes
    context = HVAC.apply_hvac(@model, spec, strict: true)
    assert_empty(context.unread_keys)

    assert_equal({ 'tags' => ['B-2'], 'pages' => [14], 'row' => { 'make' => 'Acme', 'mbh' => 500 } }, META.of(@model.getBoilerHotWaterByName('Boiler 2').get))
    assert_equal({ 'tags' => ['P-1'], 'pages' => [15] }, META.of(@model.getPumpVariableSpeedByName('P-1').get))
    assert_equal({ 'tags' => ['HWL'] }, META.of(@model.getPlantLoopByName('HW Loop').get))
    assert_equal({ 'tags' => ['CU-1'] }, META.of(@model.getAirConditionerVariableRefrigerantFlowByName('VRF CU').get))
    assert_equal({ 'tags' => %w[AHU-1 AHU-2] }, META.of(@model.getAirLoopHVACByName('AHU').get))
    assert_equal({ 'tags' => ['HC-1'] }, META.of(@model.getCoilHeatingWaterByName('AHU Coil').get))
    assert_equal({ 'tags' => ['VAV-1'] }, META.of(@model.getAirTerminalSingleDuctVAVNoReheatByName('Box A').get))
    assert_equal({ 'tags' => ['R-1'] }, META.of(@model.getZoneHVACBaseboardConvectiveElectricByName('Rad A').get))
  end

  def test_the_metadata_of_the_spec_is_recorded_on_the_building
    HVAC.apply_hvac(@model, spec, strict: true)
    assert_equal({ 'report' => 'source.pdf', 'pages' => [3, 4] }, META.of(@model.getBuilding, feature: META::BUILDING_FEATURE))
    assert_nil(META.of(@model.getBuilding))
  end

  def test_the_metadata_of_a_fault_is_recorded_with_the_fault
    HVAC.apply_hvac(@model, spec, strict: true)
    fault = HVAC::EnergyPlusObjects.faults(@model.getBoilerHotWaterByName('Boiler 2').get).first
    assert_equal({ 'finding' => 'scale on the tubes', 'pages' => [22] }, fault['metadata'])
    assert_equal('F-01', fault['fault_id'])
  end

  def test_objects_are_found_by_what_they_were_written_from
    HVAC.apply_hvac(@model, spec, strict: true)
    assert_equal(['Boiler 2'], META.find(@model, 'tags', 'B-2').map(&:nameString))
    assert_equal(['AHU'], META.find(@model, 'tags', 'AHU-2').map(&:nameString))
    assert_equal(['Boiler 2'], META.find(@model, 'pages', [14]).map(&:nameString))
    assert_empty(META.find(@model, 'tags', 'B-9'))
  end

  # nothing inside metadata is a creator key: an obj_type there is not a component, a loop name is
  # not a reference, and a name is not the object's
  def test_nothing_inside_metadata_is_read_as_a_creator_key
    loop = spec[:plant_loop_info].first
    loop[:metadata] = { obj_type: 'NoSuchType', spm_type: 'NoSuchManager', plant_loop_name: 'No Such Loop', name: 'Another Name', air_loop_name: 'No AHU' }
    context = HVAC.apply_hvac(@model, { plant_loop_info: [loop] }, strict: true)
    assert_empty(context.unread_keys)
    assert_equal('NoSuchType', META.of(@model.getPlantLoopByName('HW Loop').get)['obj_type'])
  end

  # a zone group entry gives each zone's objects the metadata as written: its numbers are not split
  # and its strings are not renamed
  def test_a_zone_group_entry_keeps_metadata_as_written_for_each_zone
    metadata = { tags: ['EF-1/2'], name: 'the roof fans', total_cfm: 2600.0, max_airflow_cfm: 2600.0 }
    entry = { zone_group: 'Office', zone_equipment: [{ obj_type: 'FanZoneExhaust', name: 'Exhaust', max_airflow_cfm: 2600.0, metadata: metadata }] }
    HVAC.apply_hvac(@model, { zone_info: [entry] }, strict: true)

    fans = @model.getFanZoneExhausts.sort_by(&:nameString)
    assert_equal(['Exhaust - Zone A', 'Exhaust - Zone B'], fans.map(&:nameString))
    fans.each do |fan|
      assert_in_delta(OpenStudio.convert(1300.0, 'cfm', 'm^3/s').get, fan.maximumFlowRate.get, 1.0e-6)
      assert_equal({ 'tags' => ['EF-1/2'], 'name' => 'the roof fans', 'total_cfm' => 2600.0, 'max_airflow_cfm' => 2600.0 }, META.of(fan))
    end
    resolved = HVAC.resolve_zone_groups(@model, { zone_info: [entry] })
    assert_equal([metadata, metadata], resolved[:zone_info].map { |zone_entry| zone_entry[:zone_equipment].first[:metadata] })
  end

  # reading the metadata of an object that has none makes nothing in the model
  def test_an_object_without_metadata_carries_none
    plain = Marshal.load(Marshal.dump(spec))
    strip = lambda do |node|
      case node
      when Hash then node.delete(:metadata) && nil || node.each_value { |value| strip.call(value) }
      when Array then node.each { |value| strip.call(value) }
      end
    end
    strip.call(plain)
    plain.delete(:fault_info)
    HVAC.apply_hvac(@model, plain, strict: true)
    count = @model.getAdditionalPropertiess.size
    assert_nil(META.of(@model.getBoilerHotWaterByName('Boiler 2').get))
    assert_nil(META.of(@model.getPlantLoopByName('HW Loop').get))
    assert_equal(count, @model.getAdditionalPropertiess.size)
    assert_empty(META.find(@model, 'tags', 'B-2'))
  end

  def test_metadata_that_is_not_an_object_is_refused
    error = assert_raises(ArgumentError) do
      HVAC::ComponentFactory.build({ obj_type: 'BoilerHotWater', name: 'Boiler', metadata: 'B-2' }, HVAC::BuildContext.new(@model))
    end
    assert_includes(error.message, 'metadata is an object of names and values')
  end
end
