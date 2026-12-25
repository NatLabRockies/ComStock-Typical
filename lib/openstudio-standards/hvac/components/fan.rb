module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Fan
    # Methods to create, modify, and get information about fans

    # The named fan power curves in data/fans.json, by name, parsed once per process.
    #
    # Each gives fan power as a fraction of design power, as a polynomial in the fraction of design
    # flow (power = c1 + c2*flow + c3*flow^2 + c4*flow^3, plus c5*flow^4 for the curves that give a
    # fifth coefficient), and the flow fraction below which the power stops falling. A variable
    # volume fan takes the coefficients directly; a FanSystemModel takes them as a cubic or quartic
    # curve. A fan preset names one as its fan_curve.
    #
    # @return [Hash{String=>Hash}] curve name => { 'coefficients' => [c1, c2, c3, c4] or [c1, ..., c5],
    #   'minimum_flow_fraction' => Double, 'notes' => String or nil }
    def self.fan_power_curves
      @fan_power_curves ||= JSON.parse(File.read(File.join(__dir__, 'data', 'fans.json')))['fan_curves'].to_h { |curve| [curve['name'], curve] }
    end

    # Modify the fan curve coefficients to reflect a specific type of control.
    #
    # @param fan_variable_volume [OpenStudio::Model::FanVariableVolume] variable volume fan object
    # @param control_type [String] the name of a fan power curve in data/fans.json (see
    #   {fan_power_curves}), for example:
    #   Single Zone VAV
    #   Multi Zone VAV with Fixed Static Pressure Setpoint
    #   Multi Zone VAV with Static Pressure Setpoint Reset
    #   Multi Zone VAV with Discharge Dampers
    #   Multi Zone VAV with Airfoil or Backward Incline riding the curve
    #   Multi Zone VAV with Airfoil or Backward Incline with Inlet Vanes
    #   Multi Zone VAV with Forward Curved fans riding the curve
    #   Multi Zone VAV with Forward Curved with Inlet Vanes
    #   Multi Zone VAV with Vane-axial with Variable Pitch Blades
    # @return [Boolean] returns true if successful, false if not
    def self.fan_variable_volume_set_control_type(fan_variable_volume, control_type: 'Multi Zone VAV with Static Pressure Setpoint Reset')
      curve = fan_power_curves[control_type]
      if curve.nil?
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.fan', "Fan control type '#{control_type}' not recognized, fan power coefficients will not be changed.")
        return false
      end

      # Set the coefficients
      coeff_a, coeff_b, coeff_c, coeff_d, coeff_e = curve['coefficients']
      CheckedSetters.checked(fan_variable_volume).setFanPowerCoefficient1(coeff_a)
      CheckedSetters.checked(fan_variable_volume).setFanPowerCoefficient2(coeff_b)
      CheckedSetters.checked(fan_variable_volume).setFanPowerCoefficient3(coeff_c)
      CheckedSetters.checked(fan_variable_volume).setFanPowerCoefficient4(coeff_d)
      # zero for a cubic, which is also the fan's default, so a quartic's term does not linger
      CheckedSetters.checked(fan_variable_volume).setFanPowerCoefficient5(coeff_e || 0.0)

      # Set the fan minimum power
      CheckedSetters.checked(fan_variable_volume).setFanPowerMinimumFlowRateInputMethod('Fraction')
      CheckedSetters.checked(fan_variable_volume).setFanPowerMinimumFlowFraction(curve['minimum_flow_fraction'])

      OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC.fan', "For #{fan_variable_volume.name}: Set fan curve coefficients to reflect control type of '#{control_type}'.")

      return true
    end

    # Changes the fan motor efficiency and also the fan total efficiency
    # at the same time, preserving the impeller efficiency.
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @param motor_eff [Double] motor efficiency (0.0 to 1.0)
    # @return [Boolean] returns true if successful, false if not
    def self.fan_change_motor_efficiency(fan, motor_eff)
      # Calculate the existing impeller efficiency
      existing_motor_eff = 0.7
      if fan.to_FanZoneExhaust.empty?
        existing_motor_eff = fan.motorEfficiency
      end
      existing_total_eff = fan.fanEfficiency
      existing_impeller_eff = existing_total_eff / existing_motor_eff

      # Calculate the new total efficiency
      new_total_eff = motor_eff * existing_impeller_eff

      # Set the revised motor and total fan efficiencies
      if fan.to_FanZoneExhaust.is_initialized
        fan.setFanEfficiency(new_total_eff)
      else
        fan.setFanEfficiency(new_total_eff)
        fan.setMotorEfficiency(motor_eff)
      end
      return true
    end

    # Changes the fan impeller efficiency and also the fan total efficiency
    # at the same time, preserving the motor efficiency.
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @param impeller_eff [Double] impeller efficiency (0.0 to 1.0)
    # @return [Boolean] returns true if successful, false if not
    def self.fan_change_impeller_efficiency(fan, impeller_eff)
      # Get the existing motor efficiency
      existing_motor_eff = 0.7
      if fan.to_FanZoneExhaust.empty?
        existing_motor_eff = fan.motorEfficiency
      end

      # Calculate the new total efficiency
      new_total_eff = existing_motor_eff * impeller_eff

      # Set the revised motor and total fan efficiencies
      fan.setFanEfficiency(new_total_eff)
      return true
    end

    # Determines the design fan flow (m3/s)
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @return [Double] design fan flow
    def self.fan_design_air_flow(fan)
      # Get design supply air flow rate (whether autosized or hard-sized)
      dsn_air_flow_m3_per_s = if fan.to_FanZoneExhaust.empty?
                                if fan.maximumFlowRate.is_initialized
                                  fan.maximumFlowRate.get
                                elsif fan.autosizedMaximumFlowRate.is_initialized
                                  fan.autosizedMaximumFlowRate.get
                                else
                                  OpenStudio.logFree(OpenStudio::Error, 'openstudio.standards.Fan', "The maximum flow rate for fan '#{fan.name}' was neither specified nor set to Autosize.")
                                end
                              else
                                if fan.maximumFlowRate.is_initialized
                                  fan.maximumFlowRate.get
                                else
                                  OpenStudio.logFree(OpenStudio::Error, 'openstudio.standards.Fan', "The maximum flow rate for exhaust fan '#{fan.name}' was not specified.")
                                end
                              end
      return dsn_air_flow_m3_per_s
    end

    # Determines the fan power (W) based on
    # flow rate, pressure rise, and total fan efficiency(impeller eff * motor eff)
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @return [Double] fan power in watts
    def self.fan_fanpower(fan)
      # Get the total fan efficiency,
      # which in E+ includes both motor and
      # impeller efficiency.
      fan_total_eff = fan.fanEfficiency

      # Get the pressure rise (Pa)
      pressure_rise_pa = fan.pressureRise

      # Calculate the fan power (W)
      fan_power_w = pressure_rise_pa * OpenstudioStandards::HVAC.fan_design_air_flow(fan) / fan_total_eff

      return fan_power_w
    end

    # Determines the brake horsepower of the fan based on fan power and fan motor efficiency.
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @return [Double] brake horsepower
    def self.fan_brake_horsepower(fan)
      # Get the fan motor efficiency
      existing_motor_eff = 0.7
      if fan.to_FanZoneExhaust.empty?
        existing_motor_eff = fan.motorEfficiency
      end

      # Get the fan power (W)
      fan_power_w = OpenstudioStandards::HVAC.fan_fanpower(fan)

      # Calculate the brake horsepower (bhp)
      fan_bhp = fan_power_w * existing_motor_eff / 746

      return fan_bhp
    end

    # Determines the horsepower of the fan motor, including motor efficiency and fan impeller efficiency.
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @return [Double] motor horsepower
    def self.fan_motor_horsepower(fan)
      # Get the fan power
      fan_power_w = OpenstudioStandards::HVAC.fan_fanpower(fan)

      # Convert to HP
      fan_hp = fan_power_w / 745.7 # 745.7 W/HP

      return fan_hp
    end

    # Zone exhaust fans, fan coil unit fans, and powered VAV terminal fans all count
    # as small fans and get different impeller efficiencies and motor efficiencies than other fans
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @return [Boolean] returns true if it is a small fan, false if not
    def self.fan_small_fan?(fan)
      is_small = false

      # Exhaust fan
      if fan.to_FanZoneExhaust.is_initialized
        is_small = true
      # Fan coil unit, unit heater, PTAC, PTHP, VRF terminals, WSHP, ERV
      elsif fan.containingZoneHVACComponent.is_initialized
        zone_hvac = fan.containingZoneHVACComponent.get
        if zone_hvac.to_ZoneHVACFourPipeFanCoil.is_initialized
          is_small = true
        # elsif zone_hvac.to_ZoneHVACUnitHeater.is_initialized
        #   is_small = true
        elsif zone_hvac.to_ZoneHVACPackagedTerminalAirConditioner.is_initialized || zone_hvac.to_ZoneHVACPackagedTerminalHeatPump.is_initialized || zone_hvac.to_ZoneHVACTerminalUnitVariableRefrigerantFlow.is_initialized || zone_hvac.to_ZoneHVACWaterToAirHeatPump.is_initialized || zone_hvac.to_ZoneHVACEnergyRecoveryVentilator.is_initialized
          is_small = true
        end
      # Powered VAV terminal
      elsif fan.containingHVACComponent.is_initialized
        zone_hvac = fan.containingHVACComponent.get
        if zone_hvac.to_AirTerminalSingleDuctParallelPIUReheat.is_initialized || zone_hvac.to_AirTerminalSingleDuctSeriesPIUReheat.is_initialized
          is_small = true
        end
      end

      return is_small
    end

    # Find the actual rated fan power per flow (W/CFM) by querying the sql file
    #
    # @param fan [OpenStudio::Model::StraightComponent] fan object, allowable types:
    #   FanConstantVolume, FanOnOff, FanVariableVolume, and FanZoneExhaust
    # @return [Double] rated power consumption per flow in watters per cfm, W*min/ft^3
    def self.fan_rated_w_per_cfm(fan)
      # Get design power (whether autosized or hard-sized)
      rated_power_w = OpenstudioStandards::HVAC.fan_fanpower(fan)

      if fan.maximumFlowRate.is_initialized
        max_m3_per_s = fan.ratedFlowRate.get
      elsif fan.autosizedMaximumFlowRate.is_initialized
        max_m3_per_s = fan.autosizedMaximumFlowRate.get
      else
        OpenStudio.logFree(OpenStudio::Error, 'openstudio.standards.Fan', "For #{fan.name}, could not find fan Maximum Flow Rate, cannot determine w per cfm correctly.")
        return false
      end

      rated_w_per_m3s = rated_power_w / max_m3_per_s

      rated_w_per_cfm = OpenStudio.convert(rated_w_per_m3s, 'W*s/m^3', 'W*min/ft^3').get

      return rated_w_per_cfm
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # The OpenStudio fan class for each packaged fan preset type.
      FAN_PRESET_CLASSES = { 'OnOff' => 'FanOnOff', 'ConstantVolume' => 'FanConstantVolume', 'VariableVolume' => 'FanVariableVolume' }.freeze

      # The packaged fan presets in data/fans.json, by name, parsed once per process.
      #
      # @return [Hash{String=>Hash}] preset name => preset data
      def self.fan_presets
        @fan_presets ||= JSON.parse(File.read(File.join(__dir__, 'data', 'fans.json')))['fans'].to_h { |fan| [fan['name'], fan] }
      end

      # Build a fan from a packaged preset in data/fans.json. The preset selects the fan class (so it
      # wins over the spec's obj_type) and supplies the efficiencies, pressure rise, motor heat fraction
      # and, for a variable volume fan, the part-load curve control type. A value the spec states
      # replaces the preset's, as it does on every other component with a preset. The preset's minimum
      # flow fields are not applied; the curve control type sets the minimum flow fraction.
      #
      # @param spec [Hash] a fan spec with a preset
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::StraightComponent] the fan
      # @raise [ArgumentError] for a preset not in data/fans.json
      def self.build_fan_preset(spec, context)
        data = fan_presets[spec[:preset].to_s]
        raise ArgumentError, "unknown fan preset '#{spec[:preset]}'" if data.nil?

        klass = FAN_PRESET_CLASSES[data['type']]
        raise ArgumentError, "fan preset '#{spec[:preset]}' has type '#{data['type']}', which no fan class takes" if klass.nil?

        fan = OpenStudio::Model.const_get(klass).new(context.model)
        fan.setName(spec[:name]) if spec[:name]
        StatedValues.defaults do
          checked(fan).setFanEfficiency(data['fan_efficiency']) unless data['fan_efficiency'].nil?
          checked(fan).setPressureRise(OpenStudio.convert(data['pressure_rise'], 'inH_{2}O', 'Pa').get) unless data['pressure_rise'].nil?
          checked(fan).setMotorEfficiency(data['motor_efficiency']) unless data['motor_efficiency'].nil?
          checked(fan).setMotorInAirstreamFraction(data['motor_in_airstream_fraction']) unless data['motor_in_airstream_fraction'].nil?
          if klass == 'FanVariableVolume' && data['fan_curve'] && !OpenstudioStandards::HVAC.fan_variable_volume_set_control_type(fan, control_type: data['fan_curve'])
            raise ArgumentError, "fan preset '#{spec[:preset]}': fan curve '#{data['fan_curve']}' is not a recognized curve type"
          end
        end

        klass == 'FanVariableVolume' ? apply_fan_variable_volume(fan, spec) : apply_fan_fields(fan, spec)
      end

      # @param spec [Hash] a FanOnOff spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::FanOnOff] the fan
      def self.build_fan_on_off(spec, context)
        apply_fan_fields(OpenStudio::Model::FanOnOff.new(context.model), spec)
      end

      # @param spec [Hash] a FanConstantVolume spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::FanConstantVolume] the fan
      def self.build_fan_constant_volume(spec, context)
        apply_fan_fields(OpenStudio::Model::FanConstantVolume.new(context.model), spec)
      end

      # @param spec [Hash] a FanVariableVolume spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::FanVariableVolume] the fan
      def self.build_fan_variable_volume(spec, context)
        apply_fan_variable_volume(OpenStudio::Model::FanVariableVolume.new(context.model), spec)
      end

      # Apply the keys of a variable volume fan spec to a fan, new or in the model already.
      #
      # @param fan [OpenStudio::Model::FanVariableVolume] the fan
      # @param spec [Hash] the fan spec
      # @return [OpenStudio::Model::FanVariableVolume] the fan
      def self.apply_fan_variable_volume(fan, spec)
        apply_fan_fields(fan, spec)
        apply_fan_curve_type(fan, spec)
        apply_fan_power(fan, spec)
        fan
      end

      # Give a variable volume fan the part-load power a spec states: the coefficients of its power as
      # a function of flow fraction, and the flow fraction below which the power stops falling. Either
      # replaces what a preset or a curve_type gives.
      #
      # @param fan [OpenStudio::Model::FanVariableVolume] the fan
      # @param spec [Hash] the fan spec
      # @return [void]
      # @raise [ArgumentError] when there are not five coefficients
      def self.apply_fan_power(fan, spec)
        coefficients = spec[:fan_power_coefficients]
        unless coefficients.nil?
          raise ArgumentError, "fan '#{spec[:name]}': fan_power_coefficients takes 5 coefficients, got #{coefficients.size}" unless coefficients.size == 5

          coefficients.each_with_index { |value, index| checked(fan, 'fan_power_coefficients').public_send("setFanPowerCoefficient#{index + 1}", value) }
        end
        return if spec[:fan_power_min_flow_frac].nil?

        checked(fan, 'fan_power_min_flow_frac').setFanPowerMinimumFlowRateInputMethod('Fraction')
        checked(fan).setFanPowerMinimumFlowFraction(spec[:fan_power_min_flow_frac])
        nil
      end

      # Give a variable volume fan the fan curve its spec names, when it names one. A named fan curve
      # is a typed coefficient set: the key expands to power-curve coefficients.
      #
      # @param fan [OpenStudio::Model::FanVariableVolume] the fan
      # @param spec [Hash] the fan spec
      # @return [void]
      # @raise [ArgumentError] for a curve type not in data/fans.json
      def self.apply_fan_curve_type(fan, spec)
        return if spec[:curve_type].nil? || OpenstudioStandards::HVAC.fan_variable_volume_set_control_type(fan, control_type: spec[:curve_type])

        raise ArgumentError, "fan '#{spec[:name]}': curve_type '#{spec[:curve_type]}' is not a recognized curve type"
      end

      # Design power comes from the most specific input given: an electric power (W), else a power
      # per unit flow (W/cfm), else the total efficiency with the pressure rise. A curve_type gives
      # the part-load power curve (see apply_fan_system_model_curve).
      #
      # @return [OpenStudio::Model::FanSystemModel] the fan
      def self.build_fan_system_model(spec, context)
        fan = OpenStudio::Model::FanSystemModel.new(context.model)
        pressure = fan_pressure_rise(spec)
        checked(fan).setDesignPressureRise(pressure) unless pressure.nil?
        checked(fan).setFanTotalEfficiency(spec[:fan_total_eff]) if spec[:fan_total_eff]
        if spec[:fan_power_w]
          checked(fan).setDesignElectricPowerConsumption(spec[:fan_power_w])
        elsif spec[:w_per_cfm]
          checked(fan).setDesignPowerSizingMethod('PowerPerFlow')
          checked(fan).setElectricPowerPerUnitFlowRate(spec[:w_per_cfm] / OpenStudio.convert(1.0, 'cfm', 'm^3/s').get)
        elsif spec[:fan_total_eff]
          checked(fan).setDesignPowerSizingMethod('TotalEfficiencyAndPressure')
        end
        checked(fan).setMotorEfficiency(spec[:motor_eff]) if spec[:motor_eff]
        checked(fan).setMotorInAirStreamFraction(spec[:motor_airstream_frac]) if spec[:motor_airstream_frac]
        checked(fan).setEndUseSubcategory(spec[:enduse_subcat]) if spec[:enduse_subcat]
        checked(fan).setSpeedControlMethod(spec[:speed_ctrl_method]) if spec[:speed_ctrl_method]
        apply_fan_system_model_curve(fan, spec, context) if spec[:curve_type]
        # discrete speeds as [flow fraction, electric power fraction] pairs
        (spec[:speeds] || []).each { |flow, power| checked(fan).addSpeed(flow.to_f, power.to_f) } if spec[:speed_ctrl_method] == 'Discrete'
        max_flow = Quantities.resolve(spec, 'max_airflow', :air_flow)
        checked(fan).setDesignMaximumAirFlowRate(max_flow) unless max_flow.nil?
        fan
      end

      # Give a FanSystemModel a named fan power curve from data/fans.json: its electric power
      # fraction as a cubic (or, given five coefficients, quartic) curve of flow fraction, and the flow fraction below which the power
      # stops falling. A power curve describes a continuously variable fan, so the speed control
      # method becomes Continuous. Fans naming the same curve type share one curve object.
      #
      # @param fan [OpenStudio::Model::FanSystemModel] the fan
      # @param spec [Hash] the fan spec, with a curve_type
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] for a curve type not in data/fans.json, or one given with Discrete speed control
      def self.apply_fan_system_model_curve(fan, spec, context)
        data = OpenstudioStandards::HVAC.fan_power_curves[spec[:curve_type].to_s]
        raise ArgumentError, "fan '#{spec[:name]}': curve_type '#{spec[:curve_type]}' is not a recognized curve type" if data.nil?
        if spec[:speed_ctrl_method] == 'Discrete'
          raise ArgumentError, "fan '#{spec[:name]}': curve_type describes a continuously variable fan and cannot be given with speed_ctrl_method 'Discrete'"
        end

        curve = Coefficients.build_curve(context, { type: data['coefficients'].size == 5 ? 'Quartic' : 'Cubic', name: "#{spec[:curve_type]} Fan Power Curve", shared: true,
                                                    coefficients: data['coefficients'], min_x: 0.0, max_x: 1.0 })
        checked(fan).setSpeedControlMethod('Continuous')
        checked(fan, 'curve_type').setElectricPowerFunctionofFlowFractionCurve(curve)
        checked(fan, 'curve_type').setElectricPowerMinimumFlowRateFraction(data['minimum_flow_fraction'])
        nil
      end

      # @return [OpenStudio::Model::FanZoneExhaust] the fan
      def self.build_fan_zone_exhaust(spec, context)
        fan = OpenStudio::Model::FanZoneExhaust.new(context.model)
        checked(fan).setFanEfficiency(spec[:fan_total_eff]) if spec[:fan_total_eff]
        checked(fan).setEndUseSubcategory(spec[:enduse_subcat]) if spec[:enduse_subcat]
        pressure = fan_pressure_rise(spec)
        checked(fan).setPressureRise(pressure) unless pressure.nil?
        max_flow = Quantities.resolve(spec, 'max_airflow', :air_flow)
        checked(fan).setMaximumFlowRate(max_flow) unless max_flow.nil?
        checked(fan).setFlowFractionSchedule(context.schedule(spec[:flow_fraction_sch_name])) if spec[:flow_fraction_sch_name]
        checked(fan).setSystemAvailabilityManagerCouplingMode(spec[:system_availability_coupling_mode]) if spec[:system_availability_coupling_mode]
        if spec[:balanced_exhaust_fraction_sch_name]
          checked(fan).setBalancedExhaustFractionSchedule(context.schedule(spec[:balanced_exhaust_fraction_sch_name]))
        end
        fan
      end

      # Apply the fields shared by the simple fan types directly from the spec.
      #
      # @param fan [OpenStudio::Model::ModelObject] a FanOnOff, FanConstantVolume, or FanVariableVolume
      # @param spec [Hash] the component spec
      # @return [OpenStudio::Model::ModelObject] the fan
      def self.apply_fan_fields(fan, spec)
        checked(fan).setFanEfficiency(spec[:fan_total_eff]) if spec[:fan_total_eff]
        checked(fan).setMotorEfficiency(spec[:motor_eff]) if spec[:motor_eff]
        checked(fan).setMotorInAirstreamFraction(spec[:motor_airstream_frac]) if spec[:motor_airstream_frac]
        checked(fan).setEndUseSubcategory(spec[:enduse_subcat]) if spec[:enduse_subcat]
        pressure = fan_pressure_rise(spec)
        checked(fan).setPressureRise(pressure) unless pressure.nil?
        max_flow = Quantities.resolve(spec, 'max_airflow', :air_flow)
        checked(fan).setMaximumFlowRate(max_flow) unless max_flow.nil?
        fan
      end

      # The pressure rise a fan spec states. pressure_rise_override_* is the older name of
      # pressure_rise_*, from when a preset's pressure rise won over the latter; it is still read, and
      # read first.
      #
      # @param spec [Hash] the fan spec
      # @return [Double, nil] the pressure rise (Pa), or nil when the spec states none
      def self.fan_pressure_rise(spec)
        Quantities.resolve(spec, 'pressure_rise_override', :pressure) || Quantities.resolve(spec, 'pressure_rise', :pressure)
      end
    end
  end
end
