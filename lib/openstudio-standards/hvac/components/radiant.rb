module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Radiant
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::ZoneHVACHighTemperatureRadiant] the radiant heater
      def self.build_high_temperature_radiant(spec, context)
        radiant = OpenStudio::Model::ZoneHVACHighTemperatureRadiant.new(context.model)
        checked(radiant).setFuelType(spec[:heating_type]) if spec[:heating_type]
        checked(radiant).setCombustionEfficiency(spec[:combustion_efficiency]) if spec[:combustion_efficiency]
        checked(radiant).setFractionofInputConvertedtoRadiantEnergy(spec[:radiant_fraction]) if spec[:radiant_fraction]
        checked(radiant).setHeatingSetpointTemperatureSchedule(context.schedule(spec[:heating_setpoint_sch_name])) if spec[:heating_setpoint_sch_name]
        checked(radiant).setTemperatureControlType(spec[:control_type]) if spec[:control_type]
        throttling = Quantities.resolve(spec, 'throttling_range', :temperature_difference)
        checked(radiant).setHeatingThrottlingRange(throttling) unless throttling.nil?
        radiant
      end

      # @param spec [Hash] a ZoneHVACLowTemperatureRadiantElectric spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACLowTemperatureRadiantElectric] the radiant panel
      # @note The radiant surfaces (internal-source constructions) are applied by the system-level
      #   radiant setup, not this component builder.
      def self.build_low_temperature_radiant_electric(spec, context)
        heating_schedule = OpenstudioStandards::Schedules.create_constant_schedule_ruleset(
          context.model, 20.0, name: 'Radiant Electric Heating Control Temp', schedule_type_limit: 'Temperature'
        )
        radiant = OpenStudio::Model::ZoneHVACLowTemperatureRadiantElectric.new(context.model, context.model.alwaysOnDiscreteSchedule, heating_schedule)
        checked(radiant).setRadiantSurfaceType(spec[:surface_type]) if spec[:surface_type]
        checked(radiant).setMaximumElectricalPowertoPanel(spec[:max_elec_w]) if spec[:max_elec_w]
        checked(radiant).setTemperatureControlType(spec[:temp_control_type]) if spec[:temp_control_type]
        throttling = Quantities.resolve(spec, 'heat_throt_range', :temperature_difference)
        checked(radiant).setHeatingThrottlingRange(throttling) unless throttling.nil?
        radiant
      end

      # @param spec [Hash] a ZoneHVACLowTempRadiantVarFlow spec (chilled/hot water loop names)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant system
      # @note The radiant surfaces (internal-source constructions) and control strategy are applied
      #   by the system-level radiant setup, not this component builder.
      # @param spec [Hash] a ZoneHVACLowTempRadiantVarFlow spec. The heating and cooling coils are
      #   connected to the named loops; a full spec sets named coil control-temperature schedules, the
      #   control throttling range, hydronic tubing / circuit layout, availability, and temperature /
      #   setpoint control types (matching model_add_low_temp_radiant's per-zone loop). Absent fields
      #   keep the simplified defaults.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant loop
      def self.build_low_temp_radiant_var_flow(spec, context)
        heating_schedule = spec[:heating_control_temp_sch_name] ? context.schedule(spec[:heating_control_temp_sch_name]) : OpenstudioStandards::Schedules.create_constant_schedule_ruleset(context.model, 20.0, name: 'Radiant Heating Control Temp', schedule_type_limit: 'Temperature')
        cooling_schedule = spec[:cooling_control_temp_sch_name] ? context.schedule(spec[:cooling_control_temp_sch_name]) : OpenstudioStandards::Schedules.create_constant_schedule_ruleset(context.model, 26.0, name: 'Radiant Cooling Control Temp', schedule_type_limit: 'Temperature')
        throttling = Quantities.resolve(spec, 'throttling_range', :temperature_difference)

        heating_coil = OpenStudio::Model::CoilHeatingLowTempRadiantVarFlow.new(context.model, heating_schedule)
        context.name_object(heating_coil, spec[:heating_coil_name], 'heating_coil_name') if spec[:heating_coil_name]
        checked(heating_coil).setHeatingControlThrottlingRange(throttling) unless throttling.nil?
        checked(context.plant_loop(spec[:hot_water_loop_name])).addDemandBranchForComponent(heating_coil) if spec[:hot_water_loop_name]

        cooling_coil = OpenStudio::Model::CoilCoolingLowTempRadiantVarFlow.new(context.model, cooling_schedule)
        context.name_object(cooling_coil, spec[:cooling_coil_name], 'cooling_coil_name') if spec[:cooling_coil_name]
        checked(cooling_coil).setCoolingControlThrottlingRange(throttling) unless throttling.nil?
        checked(context.plant_loop(spec[:chilled_water_loop_name])).addDemandBranchForComponent(cooling_coil) if spec[:chilled_water_loop_name]

        radiant = OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow.new(context.model, radiant_availability_schedule(spec, context), heating_coil, cooling_coil)
        # OpenStudio's own default is the ceiling, and the slab goes on the floor when the spec does not say
        checked(radiant, stated: !spec[:radiant_type].nil?).setRadiantSurfaceType(choice(spec, :radiant_type, %w[floor ceiling]) == 'ceiling' ? 'Ceilings' : 'Floors')
        checked(radiant).setHydronicTubingInsideDiameter(spec[:tubing_inside_diameter_m]) if spec[:tubing_inside_diameter_m]
        checked(radiant).setNumberofCircuits(spec[:number_of_circuits]) if spec[:number_of_circuits]
        checked(radiant).setCircuitLength(spec[:circuit_length_m]) if spec[:circuit_length_m]
        checked(radiant).setTemperatureControlType(spec[:temperature_control_type]) if spec[:temperature_control_type]
        checked(radiant).setSetpointControlType(spec[:setpoint_control_type]) if spec[:setpoint_control_type]
        radiant
      end

      # The hours a radiant availability preset switches the system off, as [start, end] decimal
      # hours. 'occupancy' is off outside the occupied hours, so it has none of its own.
      RADIANT_AVAILABILITY_OFF_HOURS = { 'all_day' => nil, 'precool' => [10.0, 22.0], 'afternoon_shutoff' => [15.0, 22.0] }.freeze

      # The availability schedule of a low temperature radiant system: the named schedule, or the
      # one a preset describes, or always on.
      #
      # +radiant_lockout+ switches the system off from +radiant_lockout_start_time+ to
      # +radiant_lockout_end_time+ (12 to 20 when absent) and takes the place of
      # +radiant_availability_type+: 'all_day', 'precool' (off 10 to 22, so the slab is charged
      # overnight), 'afternoon_shutoff' (off 15 to 22) or 'occupancy' (on from +model_occ_hr_start+
      # to +model_occ_hr_end+, 6 to 18 when absent). A preset schedule is shared by the radiant
      # systems that ask for the same one.
      #
      # @param spec [Hash] the radiant spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::Schedule] the availability schedule
      # @raise [ArgumentError] when a named schedule is given together with a preset
      def self.radiant_availability_schedule(spec, context)
        lockout = spec[:radiant_lockout]
        preset = lockout ? nil : choice(spec, :radiant_availability_type, RADIANT_AVAILABILITY_OFF_HOURS.keys + ['occupancy'])
        if spec[:schedule_name]
          if lockout || preset
            raise ArgumentError, "#{spec[:obj_type]} '#{spec[:name]}': schedule_name names the availability schedule, " \
                                 'so it cannot be given with radiant_availability_type or radiant_lockout'
          end
          return context.schedule(spec[:schedule_name])
        end
        return context.model.alwaysOnDiscreteSchedule if !lockout && (preset.nil? || preset == 'all_day')

        if lockout
          off = [spec.fetch(:radiant_lockout_start_time, 12.0), spec.fetch(:radiant_lockout_end_time, 20.0)]
          name = "Radiant Availability - Locked Out #{off[0]} to #{off[1]}"
        elsif preset == 'occupancy'
          # off from the end of occupancy, around midnight, to its start
          off = [spec.fetch(:model_occ_hr_end, 18.0), spec.fetch(:model_occ_hr_start, 6.0)]
          name = "Radiant Availability - Occupied #{off[1]} to #{off[0]}"
        else
          off = RADIANT_AVAILABILITY_OFF_HOURS.fetch(preset)
          name = "Radiant Availability - #{preset}"
        end
        existing = context.model.getScheduleRulesetByName(name)
        return existing.get if existing.is_initialized

        radiant_off_period_schedule(context.model, name, off[0], off[1])
      end

      # A daily on/off schedule that is off from one decimal hour to another, wrapping past
      # midnight when the period ends before it starts.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param name [String] the schedule name
      # @param off_start [Numeric] decimal hour the off period starts
      # @param off_end [Numeric] decimal hour the off period ends
      # @return [OpenStudio::Model::ScheduleRuleset] the schedule
      def self.radiant_off_period_schedule(model, name, off_start, off_end)
        time = ->(hour) { OpenStudio::Time.new(0, hour.to_i, ((hour % 1) * 60).round, 0) }
        schedule = OpenStudio::Model::ScheduleRuleset.new(model)
        schedule.setName(name)
        day = schedule.defaultDaySchedule
        day.setName("#{name} Default")
        if off_end > off_start
          checked(day).addValue(time.call(off_start), 1.0) if off_start.positive?
          checked(day).addValue(time.call(off_end), 0.0)
          checked(day).addValue(time.call(24), 1.0) if off_end < 24
        elsif off_start > off_end
          checked(day).addValue(time.call(off_end), 0.0) if off_end.positive?
          checked(day).addValue(time.call(off_start), 1.0)
          checked(day).addValue(time.call(24), 0.0) if off_start < 24
        else
          checked(day).addValue(time.call(24), 1.0)
        end
        limits = OpenstudioStandards::Schedules.create_schedule_type_limits(model, standard_schedule_type_limit: 'OnOff')
        checked(schedule).setScheduleTypeLimits(limits)
        schedule
      end
    end
  end
end
