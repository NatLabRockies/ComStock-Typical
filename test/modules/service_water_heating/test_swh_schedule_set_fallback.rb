require_relative '../../helpers/minitest_helper'

# The hot water schedule a space type's parametric schedule set names is only used once the
# parametric schedule pass has built it. On the prototype schedule path it never exists, and
# asking model_add_schedule for it logged an error that failed create_typical_building_from_model.
class TestServiceWaterHeatingScheduleSetFallback < Minitest::Test
  SCHEDULE_SET = 'office schedule set'.freeze
  HOT_WATER_SCHEDULE = 'office hot water equipment'.freeze

  def setup
    @swh = OpenstudioStandards::ServiceWaterHeating
    @model = OpenStudio::Model::Model.new
    @space_type = OpenStudio::Model::SpaceType.new(@model)
    @space_type.setName('Office')
    @space_type.additionalProperties.setFeature('schedule_set', SCHEDULE_SET)
  end

  def test_shipped_set_names_the_schedule
    record = JSON.parse(File.read(File.join(__dir__, '../../../lib/openstudio-standards/schedules/data/default_parametric_schedule_set.json')),
                        symbolize_names: true).find { |set| set[:schedule_set_name] == SCHEDULE_SET }
    refute_nil(record, "the shipped data has no '#{SCHEDULE_SET}' schedule set; pick another for this test")
    assert_equal(HOT_WATER_SCHEDULE, record[:hot_water_equipment_schedule])
  end

  def test_schedule_not_in_model_falls_back
    assert_nil(@swh.space_type_hot_water_schedule_name(@space_type),
               'a schedule the parametric pass never built must not be handed to model_add_schedule')
  end

  def test_schedule_in_model_is_used
    schedule = OpenStudio::Model::ScheduleRuleset.new(@model)
    schedule.setName(HOT_WATER_SCHEDULE)
    assert_equal(HOT_WATER_SCHEDULE, @swh.space_type_hot_water_schedule_name(@space_type))
  end

  def test_space_type_without_schedule_set
    space_type = OpenStudio::Model::SpaceType.new(@model)
    assert_nil(@swh.space_type_hot_water_schedule_name(space_type))
  end
end
