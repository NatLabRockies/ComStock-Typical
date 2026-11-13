module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoilHeatingDesuperheater] the coil
      def self.build_coil_heating_desuperheater(spec, context)
        coil = OpenStudio::Model::CoilHeatingDesuperheater.new(context.model)
        checked(coil).setHeatReclaimRecoveryEfficiency(spec[:reclaim_eff]) if spec[:reclaim_eff]
        coil
      end
    end
  end
end
