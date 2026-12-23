module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilHeatingElectric spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingElectric] the coil
      def self.build_coil_heating_electric(spec, context)
        coil = OpenStudio::Model::CoilHeatingElectric.new(context.model)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        checked(coil).setNominalCapacity(capacity) unless capacity.nil?
        # Written explicitly. It is also the OpenStudio default, so the model behaves the same either
        # way, but a coil that leaves the field blank does not match the prototype models object for
        # object.
        checked(coil, stated: !spec[:efficiency].nil?).setEfficiency(spec[:efficiency] || 1.0)
        coil
      end
    end
  end
end
