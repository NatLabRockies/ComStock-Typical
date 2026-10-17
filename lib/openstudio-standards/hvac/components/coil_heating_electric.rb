module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Create CoilHeatingElectric object
    #
    # @param model [OpenStudio::Model::Model] OpenStudio model object
    # @param air_loop_node [<OpenStudio::Model::Node>] the coil will be placed on this node of the air loop
    # @param name [String] the name of the system, or nil in which case it will be defaulted
    # @param schedule [String] name of the availability schedule, or [<OpenStudio::Model::Schedule>] Schedule object, or nil in which case default to always on
    # @param nominal_capacity [Double] rated nominal capacity
    # @param efficiency [Double] rated heating efficiency
    # @return [OpenStudio::Model::CoilHeatingElectric] the electric heating coil
    def self.create_coil_heating_electric(model,
                                          air_loop_node: nil,
                                          name: 'Electric Htg Coil',
                                          schedule: nil,
                                          nominal_capacity: nil,
                                          efficiency: 1.0)
      htg_coil = OpenStudio::Model::CoilHeatingElectric.new(model)

      # add to air loop if specified
      htg_coil.addToNode(air_loop_node) unless air_loop_node.nil?

      # set coil name
      htg_coil.setName(name)

      # set coil availability schedule
      if schedule.nil?
        # default always on
        coil_availability_schedule = model.alwaysOnDiscreteSchedule
      elsif schedule.instance_of?(String)
        coil_availability_schedule = model_add_schedule(model, schedule)

        if coil_availability_schedule.nil? && schedule == 'alwaysOffDiscreteSchedule'
          coil_availability_schedule = model.alwaysOffDiscreteSchedule
        elsif coil_availability_schedule.nil?
          coil_availability_schedule = model.alwaysOnDiscreteSchedule
        end
      elsif !schedule.to_Schedule.empty?
        coil_availability_schedule = schedule
      end
      htg_coil.setAvailabilitySchedule(coil_availability_schedule)

      # set capacity
      htg_coil.setNominalCapacity(nominal_capacity) unless nominal_capacity.nil?

      # set efficiency
      htg_coil.setEfficiency(efficiency) unless efficiency.nil?

      return htg_coil
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilHeatingElectric spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingElectric] the coil
      def self.build_coil_heating_electric(spec, context)
        coil = OpenStudio::Model::CoilHeatingElectric.new(context.model)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        coil.setNominalCapacity(capacity) unless capacity.nil?
        # Written explicitly, as the shared creator does. It is also the OpenStudio default, so the
        # model behaves the same either way, but a coil that leaves the field blank does not match
        # the checked-in prototype models object for object.
        coil.setEfficiency(spec[:efficiency] || 1.0)
        coil
      end
    end
  end
end
