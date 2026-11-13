module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:ThermalStorage
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::ThermalStorageIceDetailed] the ice storage
      def self.build_ice_storage(spec, context)
        ice = OpenStudio::Model::ThermalStorageIceDetailed.new(context.model)
        checked(ice).setCapacity(spec[:capacity_gj]) if spec[:capacity_gj]
        ice
      end
    end
  end
end
