module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoilCoolingDXTwoStageWithHumidityControlMode] the coil (default performance)
      def self.build_coil_cooling_dx_two_stage(spec, context)
        OpenStudio::Model::CoilCoolingDXTwoStageWithHumidityControlMode.new(context.model)
      end
    end
  end
end
