module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:VrfBuilder
    # Builds variable refrigerant flow condensing units from the vrf_info spec.
    #
    # A condensing unit (AirConditionerVariableRefrigerantFlow) is created and registered in the
    # context by name; variable refrigerant flow terminals (zone equipment) reference it by cu_name
    # and attach themselves to it when they are built. Condensing units are built before air systems
    # and zones so the terminals can resolve them.
    module VrfBuilder
      # Build a condensing unit from one vrfSystem spec and register it.
      #
      # @param spec [Hash] a vrfSystem spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        condensing_unit = ComponentFactory.build_air_conditioner_vrf(spec, context)
        context.name_object(condensing_unit, spec[:name], system: true) if spec[:name]
        Metadata.record(condensing_unit, spec)
        context.register_vrf_cu(spec[:name], condensing_unit)
        condensing_unit
      end
    end
  end
end
