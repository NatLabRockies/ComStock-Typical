module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:SourceSchedule
    # Turns a plant source off, so that the other sources of its loop take its load: while a
    # schedule is 0 (a district source available on weekdays in summer only, beside chillers that
    # run all year), or at all times (a boiler that is installed and never run).
    #
    # A plant source has no availability schedule. A district source's capacity fraction schedule
    # does not do this. EnergyPlus hands the source its load by its nominal capacity whatever the
    # fraction, the source then delivers none of it, and the loop drifts from its setpoint until the
    # load beyond that capacity reaches the next source. In a two day run of a 40 kW load on a
    # 100 kW district source listed before a chiller, the loop ran at 17 C against a 6.7 C setpoint.
    #
    # What takes a source out of the dispatch is the supervisory actuator of its plant component,
    # set by an EnergyManagementSystem program. Two things decide whether that program does
    # anything, and each was seen to fail in a run:
    # - EnergyPlus clears a plant component's override at the start of every HVAC time step, so
    #   the program is called inside the HVAC iteration loop. The override of a program called
    #   before it (BeginTimestepBeforePredictor, AfterPredictorBeforeHVACManagers) is gone when the
    #   plant is simulated, and the source runs at all hours.
    # - A value above 0 does not release the source: it loads the source to that fraction of its
    #   capacity and keeps it out of the dispatch, where a cooling source then delivers nothing.
    #   The program releases the source with Null.
    module SourceSchedule
      # The EnergyPlus actuated component type of each source that can be turned off this way, by
      # OpenStudio object type: those run in EnergyPlus with it (see the integration tests). The
      # names after 'Plant Component' are those of EnergyPlus 23.2 and later (OpenStudio 3.7),
      # which renamed district heating. A steam boiler is a hot water boiler in the model, and its
      # actuator is renamed with it when the EnergyPlus input is written.
      COMPONENT_TYPES = {
        'OS_DistrictCooling' => 'Plant Component DistrictCooling',
        'OS_DistrictHeating_Water' => 'Plant Component DistrictHeating:Water',
        'OS_DistrictHeating_Steam' => 'Plant Component DistrictHeating:Steam',
        'OS_Boiler_HotWater' => 'Plant Component Boiler:HotWater',
        'OS_Chiller_Electric_EIR' => 'Plant Component Chiller:Electric:EIR'
      }.freeze

      # The control type of the actuator that turns a plant component off.
      CONTROL_TYPE = 'On/Off Supervisory'.freeze

      # The calling point of the program: the one after EnergyPlus clears the override.
      CALLING_POINT = 'InsideHVACSystemIterationLoop'.freeze

      # Whether a source can be turned off this way.
      #
      # @param object [OpenStudio::Model::ModelObject] the source
      # @return [Boolean] true for a district source, a boiler and an electric chiller
      def self.applies?(object)
        COMPONENT_TYPES.key?(object.iddObjectType.valueName)
      end

      # Turn a source off while a schedule is 0. Builds a sensor of the schedule's value, the
      # source's supervisory actuator, the program and its calling manager, named after the source.
      #
      # @param source [OpenStudio::Model::ModelObject] the source, already named
      # @param schedule [OpenStudio::Model::Schedule] the schedule: the source is off while it is 0
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemProgram] the program
      # @raise [ArgumentError] when the actuator is not on the source
      def self.apply(source, schedule, context)
        base = OpenstudioStandards::HVAC.ems_friendly_name(source.name.get)

        # Built through the EMS builder, as a declared ems_info section is: the objects are those a
        # spec could have written itself.
        sensor = EmsBuilder.build_sensor({ name: "#{base}_schedule",
                                           variable: 'Schedule Value',
                                           keyname: schedule.name.get }, context)
        actuator = supervisory_actuator(source, base, 'the schedule', context)
        program = EmsBuilder.build_program({ name: "#{base}_hours", body: body(sensor.name.get, actuator.name.get) }, context)
        EmsBuilder.build_calling_manager({ name: "#{base}_hours_manager",
                                           calling_point: CALLING_POINT,
                                           program_names: [program.name.get] }, context)
        program
      end

      # Turn a source off at all times: it is in the model, sized and connected, and the loop never
      # dispatches it. Builds the source's supervisory actuator, the program and its calling manager,
      # named after the source.
      #
      # @param source [OpenStudio::Model::ModelObject] the source, already named
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemProgram] the program
      # @raise [ArgumentError] when the actuator is not on the source
      def self.turn_off(source, context)
        base = OpenstudioStandards::HVAC.ems_friendly_name(source.name.get)
        actuator = supervisory_actuator(source, base, 'present_but_off', context)
        program = EmsBuilder.build_program({ name: "#{base}_off", body: off_body(actuator.name.get) }, context)
        EmsBuilder.build_calling_manager({ name: "#{base}_off_manager",
                                           calling_point: CALLING_POINT,
                                           program_names: [program.name.get] }, context)
        program
      end

      # The supervisory actuator of a source.
      #
      # @param source [OpenStudio::Model::ModelObject] the source
      # @param base [String] the stem of the names of the objects made for the source
      # @param what [String] what is being applied, for the message
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::EnergyManagementSystemActuator] the actuator
      # @raise [ArgumentError] when the actuator is not on the source
      def self.supervisory_actuator(source, base, what, context)
        actuator = EmsBuilder.build_actuator({ name: "#{base}_on",
                                               component_name: source.name.get,
                                               component_type: COMPONENT_TYPES.fetch(source.iddObjectType.valueName),
                                               control_type: CONTROL_TYPE }, context)
        # The EMS builder finds the actuated object by name, and reuses an actuator by name. Either
        # can land on another object than the source, and the program would then turn nothing off.
        actuated = actuator.actuatedComponent
        return actuator if actuated.is_initialized && actuated.get.handle == source.handle

        found = actuated.is_initialized ? "'#{actuated.get.name.get}' (#{actuated.get.iddObjectType.valueName})" : 'no object'
        raise ArgumentError, "#{what} of '#{source.name.get}' cannot be applied: actuator '#{actuator.name.get}' is on #{found}, not on the source"
      end

      # The program: off while the schedule is 0, and otherwise left to the loop's dispatch.
      #
      # @param sensor_name [String] the name of the sensor of the schedule's value
      # @param actuator_name [String] the name of the source's supervisory actuator
      # @return [String] the program body
      def self.body(sensor_name, actuator_name)
        ["IF #{sensor_name} > 0", "SET #{actuator_name} = Null", 'ELSE', "SET #{actuator_name} = 0", 'ENDIF'].join("\n")
      end

      # The program of a source that is never run.
      #
      # @param actuator_name [String] the name of the source's supervisory actuator
      # @return [String] the program body
      def self.off_body(actuator_name)
        "SET #{actuator_name} = 0"
      end
    end
  end
end
