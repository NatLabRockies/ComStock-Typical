module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:HeatExchanger
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::HeatExchangerFluidToFluid] the heat exchanger
      def self.build_hx_fluid_to_fluid(spec, context)
        hx = OpenStudio::Model::HeatExchangerFluidToFluid.new(context.model)
        checked(hx).setHeatExchangeModelType(spec[:hx_mode_type]) if spec[:hx_mode_type]
        checked(hx).setControlType(spec[:control_type]) if spec[:control_type]
        checked(hx).setHeatTransferMeteringEndUseType(spec[:hx_end_use]) if spec[:hx_end_use]
        checked(hx).setComponentOverrideCoolingControlTemperatureMode(spec[:component_override_temp_mode]) if spec[:component_override_temp_mode]
        hx
      end
    end
  end
end
