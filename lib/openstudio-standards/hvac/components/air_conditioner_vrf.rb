module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:VRF
    # Methods to create, modify, and get information about VRF systems

    # Return the cooling capacity in W of a AirConditionerVariableRefrigerantFlow
    #
    # @param air_conditioner_variable_refrigerant_flow [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] vrf unit
    # @return [Double] cooling capacity in W
    def self.air_conditioner_variable_refrigerant_flow_get_cooling_capacity(air_conditioner_variable_refrigerant_flow)
      capacity_w = nil
      if air_conditioner_variable_refrigerant_flow.grossRatedTotalCoolingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.grossRatedTotalCoolingCapacity.get
      elsif air_conditioner_variable_refrigerant_flow.autosizedGrossRatedTotalCoolingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.autosizedGrossRatedTotalCoolingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.air_conditioner_vrf', "For #{air_conditioner_variable_refrigerant_flow.name} cooling capacity is not available.")
        return 0.0
      end

      return capacity_w
    end

    # Return the heating capacity in W of a AirConditionerVariableRefrigerantFlow
    #
    # @param air_conditioner_variable_refrigerant_flow [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] vrf unit
    # @return [Double] heating capacity in W
    def self.air_conditioner_variable_refrigerant_flow_get_heating_capacity(air_conditioner_variable_refrigerant_flow)
      capacity_w = nil
      if air_conditioner_variable_refrigerant_flow.grossRatedHeatingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.grossRatedHeatingCapacity.get
      elsif air_conditioner_variable_refrigerant_flow.autosizedGrossRatedHeatingCapacity.is_initialized
        capacity_w = air_conditioner_variable_refrigerant_flow.autosizedGrossRatedHeatingCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.air_conditioner_vrf', "For #{air_conditioner_variable_refrigerant_flow.name} heating capacity is not available.")
        return 0.0
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # Build a variable refrigerant flow condensing unit from a vrf_info (vrfSystem) spec. Not in the
      # component registry: vrf_info is its own section of the spec, and VrfBuilder registers the unit
      # by name so the terminals can find it.
      #
      # The packaged preset named by curve_type (default 'default') supplies the performance curves,
      # rated COPs, operating temperature limits and piping correction lengths; explicit keys apply on
      # top. A curve for low temperatures or low part load ratios that is given without the boundary and
      # the high curve is the one for the whole range, so those of the preset are removed.
      #
      # @param spec [Hash] a vrfSystem spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @raise [ArgumentError] for a water-cooled unit, whose condenser loop vrf_info cannot name
      def self.build_air_conditioner_vrf(spec, context)
        obj_type = 'AirConditionerVariableRefrigerantFlow'
        unit = OpenStudio::Model::AirConditionerVariableRefrigerantFlow.new(context.model)
        unit.setName(spec[:name] || Coefficients.preset_default_name(obj_type))
        Coefficients.apply_preset(context, unit, obj_type, spec[:curve_type] || 'default')

        checked(unit).setAvailabilitySchedule(context.schedule(spec[:schedule_name])) if spec[:schedule_name]
        checked(unit).setGrossRatedCoolingCOP(spec[:cooling_cop]) if spec[:cooling_cop]
        checked(unit).setRatedHeatingCOP(spec[:heating_cop]) if spec[:heating_cop]
        checked(unit).setHeatPumpWasteHeatRecovery(spec[:heat_recovery]) unless spec[:heat_recovery].nil?
        condenser_type = spec[:condenser_type] || 'AirCooled'
        if condenser_type == 'WaterCooled'
          raise ArgumentError, "VRF condensing unit '#{unit.name}' is WaterCooled, but vrf_info has no key for its condenser loop"
        end

        checked(unit).setCondenserType(condenser_type) unless condenser_type == 'AirCooled'
        if spec[:master_zone_name]
          checked(unit).setZoneforMasterThermostatLocation(context.zone(spec[:master_zone_name]))
          checked(unit, stated: !spec[:priority_control_type].nil?).setMasterThermostatPriorityControlType(spec[:priority_control_type] || 'LoadPriority')
        end
        apply_vrf_capacities(unit, spec)
        apply_vrf_temperatures(unit, spec)
        apply_vrf_curves(unit, spec, context)
        apply_vrf_heat_recovery(unit, symbolize(spec[:heat_recovery_transition])) if spec[:heat_recovery_transition]
        apply_vrf_piping(unit, spec)
        unit
      end

      # Apply rated cooling and heating capacities.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the vrfSystem spec
      # @return [void]
      def self.apply_vrf_capacities(unit, spec)
        cooling = Quantities.resolve(spec, 'cooling_rated_total_capacity', :capacity)
        checked(unit).setGrossRatedTotalCoolingCapacity(cooling) unless cooling.nil?
        heating = Quantities.resolve(spec, 'heating_rated_total_capacity', :capacity)
        checked(unit).setGrossRatedHeatingCapacity(heating) unless heating.nil?
        nil
      end

      # Apply the outdoor operating temperatures and the lowest part load ratio the compressor runs at.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the vrfSystem spec
      # @return [void]
      def self.apply_vrf_temperatures(unit, spec)
        cooling = Quantities.resolve(spec, 'min_oa_temp_cooling', :temperature)
        checked(unit).setMinimumOutdoorTemperatureinCoolingMode(cooling) unless cooling.nil?
        heating = Quantities.resolve(spec, 'min_oa_temp_heating', :temperature)
        checked(unit).setMinimumOutdoorTemperatureinHeatingMode(heating) unless heating.nil?
        recovery = Quantities.resolve(spec, 'min_oa_temp_hr', :temperature)
        checked(unit).setMinimumOutdoorTemperatureinHeatRecoveryMode(recovery) unless recovery.nil?
        max_cooling = Quantities.resolve(spec, 'max_oa_temp_cooling', :temperature)
        checked(unit).setMaximumOutdoorTemperatureinCoolingMode(max_cooling) unless max_cooling.nil?
        max_heating = Quantities.resolve(spec, 'max_oa_temp_heating', :temperature)
        checked(unit).setMaximumOutdoorTemperatureinHeatingMode(max_heating) unless max_heating.nil?
        max_recovery = Quantities.resolve(spec, 'max_oa_temp_hr', :temperature)
        checked(unit).setMaximumOutdoorTemperatureinHeatRecoveryMode(max_recovery) unless max_recovery.nil?
        unless spec[:min_plr].nil?
          raise ArgumentError, "VRF condensing unit '#{unit.name}': 'min_plr' must be from 0 to 1, not #{spec[:min_plr]}" unless spec[:min_plr].between?(0, 1)

          checked(unit).setMinimumHeatPumpPartLoadRatio(spec[:min_plr])
        end
        nil
      end

      # The curves of a condensing unit, by the keys of a vrfSystem spec that give them.
      VRF_CURVES = {
        cooling_cap_ft: 'CoolingCapacityRatioModifierFunctionofLowTemperatureCurve',
        cooling_cap_ft_boundary: 'CoolingCapacityRatioBoundaryCurve',
        cooling_cap_ft_high: 'CoolingCapacityRatioModifierFunctionofHighTemperatureCurve',
        cooling_eir_ft: 'CoolingEnergyInputRatioModifierFunctionofLowTemperatureCurve',
        cooling_eir_ft_boundary: 'CoolingEnergyInputRatioBoundaryCurve',
        cooling_eir_ft_high: 'CoolingEnergyInputRatioModifierFunctionofHighTemperatureCurve',
        cooling_eir_fplr: 'CoolingEnergyInputRatioModifierFunctionofLowPartLoadRatioCurve',
        cooling_eir_fplr_high: 'CoolingEnergyInputRatioModifierFunctionofHighPartLoadRatioCurve',
        cooling_cap_fcr: 'CoolingCombinationRatioCorrectionFactorCurve',
        cooling_plf_fplr: 'CoolingPartLoadFractionCorrelationCurve',
        heating_cap_ft: 'HeatingCapacityRatioModifierFunctionofLowTemperatureCurve',
        heating_cap_ft_boundary: 'HeatingCapacityRatioBoundaryCurve',
        heating_cap_ft_high: 'HeatingCapacityRatioModifierFunctionofHighTemperatureCurve',
        heating_eir_ft: 'HeatingEnergyInputRatioModifierFunctionofLowTemperatureCurve',
        heating_eir_ft_boundary: 'HeatingEnergyInputRatioBoundaryCurve',
        heating_eir_ft_high: 'HeatingEnergyInputRatioModifierFunctionofHighTemperatureCurve',
        heating_eir_fplr: 'HeatingEnergyInputRatioModifierFunctionofLowPartLoadRatioCurve',
        heating_eir_fplr_high: 'HeatingEnergyInputRatioModifierFunctionofHighPartLoadRatioCurve',
        heating_cap_fcr: 'HeatingCombinationRatioCorrectionFactorCurve',
        heating_plf_fplr: 'HeatingPartLoadFractionCorrelationCurve',
        defrost_eir_ft: 'DefrostEnergyInputRatioModifierFunctionofTemperatureCurve'
      }.freeze

      # The curves that go on where another ends: the high range one, and the boundary of the two.
      VRF_RANGES = {
        cooling_cap_ft: %i[cooling_cap_ft_boundary cooling_cap_ft_high], cooling_eir_ft: %i[cooling_eir_ft_boundary cooling_eir_ft_high],
        cooling_eir_fplr: %i[cooling_eir_fplr_high],
        heating_cap_ft: %i[heating_cap_ft_boundary heating_cap_ft_high], heating_eir_ft: %i[heating_eir_ft_boundary heating_eir_ft_high],
        heating_eir_fplr: %i[heating_eir_fplr_high]
      }.freeze

      # Apply the performance curves the spec gives, on top of those of the preset.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the vrfSystem spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when a boundary or high range curve is given without the low range one,
      #   or one of temperature without the other, so that it would go with a curve of another unit
      def self.apply_vrf_curves(unit, spec, context)
        VRF_RANGES.each do |low, others|
          given = others.reject { |key| spec[key].nil? }
          missing = [low, *others].select { |key| spec[key].nil? }
          next if given.empty? || missing.empty?

          raise ArgumentError, "VRF condensing unit '#{unit.name}' gives #{given.join(' and ')} without #{missing.join(' and ')}"
        end
        VRF_CURVES.each { |key, curve| checked(unit, key.to_s).public_send("set#{curve}", context.curve(spec[key])) if spec[key] }
        VRF_RANGES.each { |low, others| others.each { |key| unit.public_send("reset#{VRF_CURVES[key]}") if spec[low] && spec[key].nil? } }
        checked(unit).setHeatingPerformanceCurveOutdoorTemperatureType(spec[:heating_curve_oa_temp_type]) if spec[:heating_curve_oa_temp_type]
        nil
      end

      # Apply what the unit delivers and uses just after it changes to heat recovery, over what it will
      # in steady state, and how long it takes to get there.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the heat_recovery_transition of a vrfSystem spec
      # @return [void]
      # @raise [ArgumentError] when a fraction or a time constant is negative. A fraction can be above 1
      def self.apply_vrf_heat_recovery(unit, spec)
        negative = spec.select { |_, value| value.is_a?(Numeric) && value.negative? }
        raise ArgumentError, "VRF condensing unit '#{unit.name}': heat_recovery_transition #{negative.keys.join(' and ')} must not be negative" unless negative.empty?

        checked(unit).setInitialHeatRecoveryCoolingCapacityFraction(spec[:cooling_cap_fraction]) if spec[:cooling_cap_fraction]
        checked(unit).setHeatRecoveryCoolingCapacityTimeConstant(spec[:cooling_cap_time_constant_hr]) if spec[:cooling_cap_time_constant_hr]
        checked(unit).setInitialHeatRecoveryCoolingEnergyFraction(spec[:cooling_energy_fraction]) if spec[:cooling_energy_fraction]
        checked(unit).setHeatRecoveryCoolingEnergyTimeConstant(spec[:cooling_energy_time_constant_hr]) if spec[:cooling_energy_time_constant_hr]
        checked(unit).setInitialHeatRecoveryHeatingCapacityFraction(spec[:heating_cap_fraction]) if spec[:heating_cap_fraction]
        checked(unit).setHeatRecoveryHeatingCapacityTimeConstant(spec[:heating_cap_time_constant_hr]) if spec[:heating_cap_time_constant_hr]
        checked(unit).setInitialHeatRecoveryHeatingEnergyFraction(spec[:heating_energy_fraction]) if spec[:heating_energy_fraction]
        checked(unit).setHeatRecoveryHeatingEnergyTimeConstant(spec[:heating_energy_time_constant_hr]) if spec[:heating_energy_time_constant_hr]
        nil
      end

      # Apply the length and height of the refrigerant pipes, which the capacity is corrected for.
      # The height is negative for a unit above its terminals.
      #
      # @param unit [OpenStudio::Model::AirConditionerVariableRefrigerantFlow] the condensing unit
      # @param spec [Hash] the vrfSystem spec
      # @return [void]
      # @raise [ArgumentError] when the length is negative
      def self.apply_vrf_piping(unit, spec)
        length = Quantities.resolve(spec, 'equivalent_pipe_length', :length)
        unless length.nil?
          raise ArgumentError, "VRF condensing unit '#{unit.name}': the equivalent pipe length must not be negative" if length.negative?

          checked(unit, 'equivalent_pipe_length').setEquivalentPipingLengthusedforPipingCorrectionFactorinCoolingMode(length)
          checked(unit, 'equivalent_pipe_length').setEquivalentPipingLengthusedforPipingCorrectionFactorinHeatingMode(length)
        end
        height = Quantities.resolve(spec, 'vertical_pipe_height', :length)
        checked(unit, 'vertical_pipe_height').setVerticalHeightusedforPipingCorrectionFactor(height) unless height.nil?
        nil
      end
    end
  end
end
