require_relative '../../helpers/minitest_helper'

class TestElevators < Minitest::Test
  # A building type with no elevator data is skipped and the model is still good, so the message
  # must not be an error: measures forward the log, and a registered error fails the building.
  def test_missing_elevator_data_is_a_warning
    model = OpenStudio::Model::Model.new
    space_type = OpenStudio::Model::SpaceType.new(model)
    space_type.setStandardsTemplate('90.1-2013')
    space_type.setStandardsBuildingType('RetailStripmall')
    space_type.setStandardsSpaceType('Strip mall - type 1')
    [0, 1].each do |level|
      polygon = OpenStudio::Point3dVector.new
      [[0, 0], [0, 20], [20, 20], [20, 0]].each { |x, y| polygon << OpenStudio::Point3d.new(x, y, level * 3.0) }
      space = OpenStudio::Model::Space.fromFloorPrint(polygon, 3.0, model).get
      story = OpenStudio::Model::BuildingStory.new(model)
      story.setNominalZCoordinate(level * 3.0)
      space.setBuildingStory(story)
      space.setSpaceType(space_type)
      zone = OpenStudio::Model::ThermalZone.new(model)
      space.setThermalZone(zone)
    end

    reset_log
    Standard.build('90.1-2013').model_add_elevators(model)
    messages = $OPENSTUDIO_LOG.logMessages.select { |msg| msg.logMessage.include?('Could not find elevator data for RetailStripmall') }

    refute_empty(messages, 'the missing elevator data should be reported')
    assert(messages.all? { |msg| msg.logLevel == OpenStudio::Warn }, 'missing elevator data should be a warning')
  end
end
