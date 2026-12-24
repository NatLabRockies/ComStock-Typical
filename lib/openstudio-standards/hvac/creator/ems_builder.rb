module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:EmsBuilder
    # Builds EnergyManagementSystem objects from a declarative +ems_info+ entry.
    #
    # Objects are created in the order EnergyPlus resolves references — sensors, internal variables,
    # global variables, actuators, programs, calling managers, then output variables — so a program
    # body may reference any earlier object by its runtime-language name. Sensors and actuators
    # deduplicate by name so repeated entries reuse the existing object. EMS runs last in the
    # orchestrator, after every HVAC object exists, so actuators and sensors can target any of them.
    module EmsBuilder
      extend CheckedSetters

      # Build every EnergyManagementSystem object in an ems_info entry.
      #
      # @param spec [Hash] an emsEntry spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        (spec[:sensors] || []).each { |sensor| build_sensor(sensor, context) }
        (spec[:internal_vars] || []).each { |internal_var| build_internal_variable(internal_var, context) }
        (spec[:global_vars] || []).each { |name| OpenStudio::Model::EnergyManagementSystemGlobalVariable.new(context.model, name) }
        (spec[:actuators] || []).each { |actuator| build_actuator(actuator, context) }
        (spec[:programs] || []).each do |program_spec|
          program = build_program(program_spec, context)
          # the programs of a fault carry its fault_id, so that a run can leave the fault out
          checked(program.additionalProperties, 'fault_id').setFeature(EnergyPlusObjects::FAULT_ID_FEATURE, spec[:fault_id].to_s) if spec[:fault_id]
        end
        (spec[:calling_managers] || []).each { |manager| build_calling_manager(manager, context) }
        (spec[:output_variables] || []).each { |output_variable| build_output_variable(output_variable, context) }
        nil
      end

      # Build a sensor, reusing an existing sensor of the same name.
      #
      # @param spec [Hash] a sensor spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemSensor] the sensor
      def self.build_sensor(spec, context)
        existing = context.model.getEnergyManagementSystemSensorByName(spec[:name])
        return existing.get if existing.is_initialized

        sensor = OpenStudio::Model::EnergyManagementSystemSensor.new(context.model, spec[:variable])
        context.name_object(sensor, spec[:name])
        raise ArgumentError, "EMS sensor '#{spec[:name]}' takes keyname or key_node, one or the other" if spec[:keyname].nil? == spec[:key_node].nil?

        checked(sensor).setKeyName(spec[:keyname] || key_node(spec[:key_node], context).nameString)
        sensor
      end

      # What a sensor's key_node may ask for of an air loop.
      AIR_LOOP_NODES = %w[outdoor_air return_air mixed_air supply_outlet].freeze

      # The node a sensor reads. OpenStudio names nodes itself, so a spec gives what the node belongs
      # to: a place on an air loop, or a component, whose outlet it is.
      #
      # @param spec [Hash] the key_node spec: air_loop_name and node, or component_name
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::Node] the node
      # @raise [ArgumentError] when there is no such node
      def self.key_node(spec, context)
        return component_node(spec[:component_name], context) if spec[:component_name]

        air_loop = context.air_loop(spec[:air_loop_name])
        place = ComponentFactory.choice(spec, :node, AIR_LOOP_NODES)
        raise ArgumentError, "key_node of air loop '#{air_loop.nameString}' needs node, one of #{AIR_LOOP_NODES.join(', ')}" if place.nil?
        return air_loop.supplyOutletNode if place == 'supply_outlet'

        outdoor_air = air_loop.airLoopHVACOutdoorAirSystem
        raise ArgumentError, "air loop '#{air_loop.nameString}' has no outdoor air system, so no #{place} node" if outdoor_air.empty?

        outdoor_air = outdoor_air.get
        case place
        when 'outdoor_air' then outdoor_air.outboardOANode.get
        when 'return_air' then outdoor_air.returnAirModelObject.get.to_Node.get
        else outdoor_air.mixedAirModelObject.get.to_Node.get
        end
      end

      # @return [OpenStudio::Model::Node] the outlet node of the component of a name
      def self.component_node(name, context)
        found = context.model.getModelObjects.select { |object| object.nameString == name.to_s && object.to_HVACComponent.is_initialized }
        raise ArgumentError, "key_node component '#{name}' is not in the model" if found.empty?
        raise ArgumentError, "key_node component_name '#{name}' is the name of #{found.size} components" if found.size > 1

        SystemRoles.air_outlet_node(found.first)
      end

      # Build an internal variable.
      #
      # @param spec [Hash] an internal_vars spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemInternalVariable] the internal variable
      def self.build_internal_variable(spec, context)
        internal_var = OpenStudio::Model::EnergyManagementSystemInternalVariable.new(context.model, spec[:data_type])
        context.name_object(internal_var, spec[:name])
        checked(internal_var).setInternalDataIndexKeyName(spec[:key_name]) if spec[:key_name]
        internal_var
      end

      # Build an actuator, reusing an existing actuator of the same name. The actuated object is a
      # named model object, or a constant schedule created (or reused) from +create_schedule_constant+.
      #
      # @param spec [Hash] an actuators spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemActuator] the actuator
      def self.build_actuator(spec, context)
        existing = context.model.getEnergyManagementSystemActuatorByName(spec[:name])
        return existing.get if existing.is_initialized

        component = actuated_component(spec, context)
        actuator = OpenStudio::Model::EnergyManagementSystemActuator.new(component, spec[:component_type], spec[:control_type])
        context.name_object(actuator, spec[:name])
        actuator
      end

      # Resolve the object an actuator drives: a constant schedule created from
      # +create_schedule_constant+, or an existing model object matched by name.
      #
      # @param spec [Hash] an actuators spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the actuated object
      # @raise [ArgumentError] when the named component is not present in the model
      def self.actuated_component(spec, context)
        return constant_schedule(spec, context) if spec.key?(:create_schedule_constant)

        found = context.model.getModelObjectByName(spec[:component_name])
        raise ArgumentError, "EMS actuator '#{spec[:name]}' references unknown component '#{spec[:component_name]}'" unless found.is_initialized

        found.get
      end

      # Create or reuse a constant schedule named after the actuator's component, used as the
      # actuated object.
      #
      # @param spec [Hash] an actuators spec with +create_schedule_constant+
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ScheduleConstant] the schedule
      def self.constant_schedule(spec, context)
        OpenstudioStandards::Schedules.create_schedule_constant(context.model, spec[:create_schedule_constant],
                                                                name: spec[:component_name],
                                                                schedule_type_limit: spec[:schedule_type_limit])
      end

      # Build a program from its newline-separated runtime-language body.
      #
      # @param spec [Hash] a programs spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemProgram] the program
      def self.build_program(spec, context)
        program = OpenStudio::Model::EnergyManagementSystemProgram.new(context.model)
        context.name_object(program, spec[:name])
        # setBody returns false for a body ending in a newline, though it sets every line.
        checked(program, 'body').setBody(spec[:body].to_s.rstrip)
        program
      end

      # Build a program calling manager and attach its named programs. One of that name the model has
      # already takes the programs as well.
      #
      # @param spec [Hash] a calling_managers spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemProgramCallingManager] the calling manager
      # @raise [ArgumentError] when a referenced program is not defined
      def self.build_calling_manager(spec, context)
        existing = context.model.getEnergyManagementSystemProgramCallingManagerByName(spec[:name].to_s)
        if existing.is_initialized
          manager = existing.get
          unless manager.callingPoint == spec[:calling_point]
            raise ArgumentError, "EMS calling manager '#{spec[:name]}' is in the model, with calling point #{manager.callingPoint} and not #{spec[:calling_point]}"
          end
        else
          manager = OpenStudio::Model::EnergyManagementSystemProgramCallingManager.new(context.model)
          context.name_object(manager, spec[:name])
          checked(manager).setCallingPoint(spec[:calling_point])
        end
        (spec[:program_names] || []).each do |program_name|
          program = context.model.getEnergyManagementSystemProgramByName(program_name)
          raise ArgumentError, "EMS calling manager '#{spec[:name]}' references unknown program '#{program_name}'" unless program.is_initialized

          checked(manager).addProgram(program.get)
        end
        manager
      end

      # Build an output variable reporting an EMS variable.
      #
      # @param spec [Hash] an output_variables spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemOutputVariable] the output variable
      def self.build_output_variable(spec, context)
        output_variable = OpenStudio::Model::EnergyManagementSystemOutputVariable.new(context.model, spec[:ems_var_name])
        context.name_object(output_variable, spec[:name])
        checked(output_variable).setTypeOfDataInVariable(spec[:data_type]) if spec[:data_type]
        checked(output_variable).setUpdateFrequency(spec[:update_freq]) if spec[:update_freq]
        checked(output_variable).setUnits(spec[:units]) if spec[:units]
        if spec[:prog_name]
          program = context.model.getEnergyManagementSystemProgramByName(spec[:prog_name])
          checked(output_variable).setEMSProgramOrSubroutineName(program.get) if program.is_initialized
        end
        output_variable
      end
    end
  end
end
