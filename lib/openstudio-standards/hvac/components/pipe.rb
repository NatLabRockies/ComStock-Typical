module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Pipe
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # A pipe that loses heat to the air around it. The air has the temperature and the velocity of
      # the schedules the spec gives.
      #
      # @param spec [Hash] the component spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::PipeIndoor] the pipe
      # @raise [ArgumentError] when a construction or a schedule it names is not in the model
      def self.build_pipe_indoor(spec, context)
        pipe = OpenStudio::Model::PipeIndoor.new(context.model)
        construction = context.model.getConstructionByName(spec[:construction_name].to_s)
        raise ArgumentError, "PipeIndoor '#{spec[:name]}': construction '#{spec[:construction_name]}' is not present in the model" if construction.empty?

        checked(pipe, 'construction_name').setConstruction(construction.get)
        diameter = Quantities.resolve(spec, 'inside_diameter', :diameter)
        checked(pipe).setPipeInsideDiameter(diameter) unless diameter.nil?
        length = Quantities.resolve(spec, 'length', :length)
        checked(pipe).setPipeLength(length) unless length.nil?
        checked(pipe).setEnvironmentType('Schedule')
        checked(pipe, 'air_temp_sch_name').setAmbientTemperatureSchedule(context.schedule(spec[:air_temp_sch_name]))
        checked(pipe, 'air_velocity_sch_name').setAmbientAirVelocitySchedule(context.schedule(spec[:air_velocity_sch_name]))
        pipe
      end
    end
  end
end
