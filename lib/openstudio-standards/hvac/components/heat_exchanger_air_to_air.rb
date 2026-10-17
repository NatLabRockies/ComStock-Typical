module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:HX
    # Methods to create, modify, and get information about heat exchangers

    # creates HeatExchangerAirToAirSensibleAndLatent object with user-input effectiveness values
    #
    # @param model [<OpenStudio::Model::Model>] OpenStudio model
    # @param name [String]
    # @param type [String] Heat Exchanger Type. One of 'Plate', 'Rotary'
    # @param economizer_lockout [Boolean] whether heat exchanger is locked out during economizing
    # @param supply_air_outlet_temperature_control [Boolean]
    # @param frost_control_type [String] heat exchanger frost control type. One of 'None', 'ExhaustAirRecirculation', 'ExhaustOnly', 'MinimumExhaustTemperature'
    # @param nominal_electric_power [Float] Nominal electric power
    # @param sensible_heating_100_eff [Float]
    # @param sensible_heating_75_eff [Float]
    # @param latent_heating_100_eff [Float]
    # @param latent_heating_75_eff [Float]
    # @param sensible_cooling_100_eff [Float]
    # @param sensible_cooling_75_eff [Float]
    # @param latent_cooling_100_eff [Float]
    # @param latent_cooling_75_eff [Float]
    # @return [<OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent>] OpenStudio HeatExchangerAirToAirSensibleAndLatent object
    def self.create_heat_exchanger_air_to_air_sensible_and_latent(model,
                                                                  name: nil,
                                                                  type: nil,
                                                                  economizer_lockout: nil,
                                                                  supply_air_outlet_temperature_control: nil,
                                                                  frost_control_type: nil,
                                                                  nominal_electric_power: nil,
                                                                  sensible_heating_100_eff: nil,
                                                                  sensible_heating_75_eff: nil,
                                                                  latent_heating_100_eff: nil,
                                                                  latent_heating_75_eff: nil,
                                                                  sensible_cooling_100_eff: nil,
                                                                  sensible_cooling_75_eff: nil,
                                                                  latent_cooling_100_eff: nil,
                                                                  latent_cooling_75_eff: nil)
      heat_exchanger = OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.new(model)
      heat_exchanger.setName(name) unless name.nil?

      unless type.nil?
        if OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.heatExchangerTypeValues.include?(type)
          heat_exchanger.setHeatExchangerType(type)
        else
          OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC', "Entered heat exchanger type #{type} not a valid type value. Enter one of #{OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.heatExchangerTypeValues}")
        end
      end

      unless frost_control_type.nil?
        if OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.frostControlTypeValues.include?(frost_control_type)
          heat_exchanger.setFrostControlType(frost_control_type)
        else
          OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC', "Entered heat exchanger frost control type #{frost_control_type} not a valid type value. Enter one of #{OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.frostControlTypeValues}")
        end
      end

      heat_exchanger.setEconomizerLockout(economizer_lockout) unless economizer_lockout.nil?
      heat_exchanger.setSupplyAirOutletTemperatureControl(supply_air_outlet_temperature_control) unless supply_air_outlet_temperature_control.nil?
      heat_exchanger.setNominalElectricPower(nominal_electric_power) unless nominal_electric_power.nil?

      if model.version < OpenStudio::VersionString.new('3.8.0')
        heat_exchanger.setSensibleEffectivenessat100HeatingAirFlow(sensible_heating_100_eff) unless sensible_heating_100_eff.nil?
        heat_exchanger.setSensibleEffectivenessat75HeatingAirFlow(sensible_heating_75_eff) unless sensible_heating_75_eff.nil?
        heat_exchanger.setLatentEffectivenessat100HeatingAirFlow(latent_heating_100_eff) unless latent_heating_100_eff.nil?
        heat_exchanger.setLatentEffectivenessat75HeatingAirFlow(latent_heating_75_eff) unless latent_heating_75_eff.nil?
        heat_exchanger.setSensibleEffectivenessat100CoolingAirFlow(sensible_cooling_100_eff) unless sensible_cooling_100_eff.nil?
        heat_exchanger.setSensibleEffectivenessat75CoolingAirFlow(sensible_cooling_75_eff) unless sensible_cooling_75_eff.nil?
        heat_exchanger.setLatentEffectivenessat100CoolingAirFlow(latent_cooling_100_eff) unless latent_cooling_100_eff.nil?
        heat_exchanger.setLatentEffectivenessat75CoolingAirFlow(latent_cooling_75_eff) unless latent_cooling_75_eff.nil?
      else
        effectiveness_inputs = Hash.new { |hash, key| hash[key] = {} }
        effectiveness_inputs['Sensible Heating'][0.75] = sensible_heating_75_eff.to_f unless sensible_heating_75_eff.nil?
        effectiveness_inputs['Sensible Heating'][1.0] = sensible_heating_100_eff.to_f unless sensible_heating_100_eff.nil?
        effectiveness_inputs['Latent Heating'][0.75] = latent_heating_75_eff.to_f unless latent_heating_75_eff.nil?
        effectiveness_inputs['Latent Heating'][1.0] = latent_heating_100_eff.to_f unless latent_heating_100_eff.nil?
        effectiveness_inputs['Sensible Cooling'][0.75] = sensible_cooling_75_eff.to_f unless sensible_cooling_75_eff.nil?
        effectiveness_inputs['Sensible Cooling'][1.0] = sensible_cooling_100_eff.to_f unless sensible_cooling_100_eff.nil?
        effectiveness_inputs['Latent Cooling'][0.75] = latent_cooling_75_eff.to_f unless latent_cooling_75_eff.nil?
        effectiveness_inputs['Latent Cooling'][1.0] = latent_cooling_100_eff.to_f unless latent_cooling_100_eff.nil?

        if effectiveness_inputs.values.all?(&:empty?)
          OpenStudio.logFree(OpenStudio::Info, 'openstudio.standards.HVAC', 'Creating heat exchanger with historical effectiveness curves')
          defaults = true
        else
          defaults = false
        end

        OpenstudioStandards::HVAC.heat_exchanger_air_to_air_set_effectiveness_values(heat_exchanger, defaults: defaults, values: effectiveness_inputs)
      end

      return heat_exchanger
    end

    # creates LookupTable objects to define effectiveness of HeatExchangerAirToAirSensibleAndLatent objects
    #
    # @param heat_exchanger [<OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent>] OpenStudio heat exchanger object to update
    # @param type [String] type of curve to create. one of 'Sensible Heating', 'Latent Heating, 'Sensible Cooling', 'Latent Cooling'
    # @param values_hash [Hash(Float=>Float)] user_input flow decimal fraction => effectiveness decimal fraction pairs, e.g. (0.75 => 0.81, 1.0 => 0.76)
    # @return [<OpenStudio::Model::TableLookup>] lookup table object
    def self.create_heat_exchanger_effectiveness_table(heat_exchanger, type, values_hash)
      # validate inputs
      types = ['Sensible Heating', 'Latent Heating', 'Sensible Cooling', 'Latent Cooling']
      unless types.include? type
        OpenStudio.logFree(OpenStudio::Error, 'openstudio.standards.HVAC', "#{__method__} requires effectiveness type as one of #{types}")
        return false
      end

      def self.validate_effectiveness_hash(values_hash)
        values_hash.all? do |key, value|
          key.is_a?(Float) && value.is_a?(Float) && key.between?(0.0, 1.0) && value.between?(0.0, 1.0)
        end
      end

      if !validate_effectiveness_hash(values_hash)
        OpenStudio.logFree(OpenStudio::Error, 'openstudio.standards.HVAC', "#{__method__} require values_hash to have keys and values between 0.0 and 1.0: #{values_hash}")
        return false
      end

      # look for existing curve
      type_a = type.split
      method_name = "#{type_a[0].downcase}Effectivenessof#{type_a[1]}AirFlowCurve"

      # use existing independent variable object if found and matches inputs
      iv = nil
      table = OpenStudio::Model::OptionalTableLookup.new
      if heat_exchanger.send(method_name).is_initialized
        table = heat_exchanger.send(method_name).get.to_TableLookup
        curve = table.get
        iv_existing = curve.independentVariables.first
        if values_hash.keys.sort == iv_existing.values.sort
          iv = iv_existing
        end
      end

      # otherwise create new independent variable
      if iv.nil?
        iv = OpenStudio::Model::TableIndependentVariable.new(heat_exchanger.model)
        iv.setName("#{heat_exchanger.name.get}_#{type.gsub(' ', '')}_IndependentVariable")
        iv.setInterpolationMethod('Linear')
        iv.setExtrapolationMethod('Linear')
        iv.setMinimumValue(0.0)
        iv.setMaximumValue(10.0)
        iv.setUnitType('Dimensionless')
        values_hash.keys.sort.each { |k| iv.addValue(k) }
      end

      # create new lookup table
      t = OpenStudio::Model::TableLookup.new(heat_exchanger.model)
      t.setName("#{heat_exchanger.name.get}_#{type.gsub(/ible|ent|ing|\s/, '')}Eff")
      t.addIndependentVariable(iv)
      t.setNormalizationMethod('DivisorOnly')
      t.setMinimumOutput(0.0)
      t.setMaximumOutput(10.0)
      t.setOutputUnitType('Dimensionless')
      values = values_hash.sort.map { |a| a[1] }
      # protect against setting normalization divisor to zero for zero effectiveness
      values[-1].zero? ? t.setNormalizationDivisor(1) : t.setNormalizationDivisor(values[-1])
      values.each { |v| t.addOutputValue(v) }

      # remove curve if found
      table.get.remove if table.is_initialized

      return t
    end

    # Applies historical default or user-input effectiveness values to a HeatExchanger:AirToAir:SensibleAndLatent object
    #
    # @param heat_exchanger [<OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent>] OpenStudio HeatExchangerAirToAirSensibleAndLatent object to update
    # @param defaults [Boolean] flag to apply historical default curves
    # @param values [Hash{String=>Hash{Float=>Float}}] user-input effectiveness values, where keys are one of
    #   'Sensible Heating', 'Latent Heating, 'Sensible Cooling', 'Latent Cooling'
    #   and value is a hash of (flow decimal fraction => effectivess decimal fraction), e.g. (0.75 => 0.81, 1.0 => 0.76)
    # @return [<OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent>] modified OpenStudio HeatExchangerAirToAirSensibleAndLatent object
    def self.heat_exchanger_air_to_air_set_effectiveness_values(heat_exchanger, defaults: false, values: nil)
      if defaults
        heat_exchanger.assignHistoricalEffectivenessCurves
        if values.nil?
          return heat_exchanger
        end
      elsif values.nil?
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC', "#{__method__} called with defaults=false and no values provided. #{heat_exchanger.name.get} will not be modified")
        return heat_exchanger
      end

      values.each do |type, values_hash|
        # ensure values_hash has one value at 100% flow
        unless values_hash.key?(1.0)
          OpenStudio.logFree(OpenStudio::Error, 'openstudio.standards.HVAC', "Effectiveness Values for #{type} do not include 100% flow effectivenss. Cannot set effectiveness curves")
          return false
        end

        lookup_table = OpenstudioStandards::HVAC.create_heat_exchanger_effectiveness_table(heat_exchanger, type, values_hash)
        type_a = type.split
        heat_exchanger.send("set#{type_a[0]}Effectivenessat100#{type_a[1]}AirFlow", values_hash[1.0])
        heat_exchanger.send("set#{type_a[0]}Effectivenessof#{type_a[1]}AirFlowCurve", lookup_table)
      end

      return heat_exchanger
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a HeatExchangerAirToAirSensibleAndLatent spec. When +hx_type+ is given the
      #   heat exchanger (and its effectiveness lookup tables) is built through the shared creator so
      #   it is byte-identical; frost control, defrost timing, and availability are applied on top.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      def self.build_hx_air_to_air(spec, context)
        hx = OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.new(context.model)
        # Named first: the effectiveness tables are named after the heat exchanger.
        hx.setName(spec[:name]) if spec[:name]
        apply_hx_type_fields(hx, spec) if spec[:hx_type]
        nominal_flow = Quantities.resolve(spec, 'nom_flow', :air_flow)
        hx.setNominalSupplyAirFlowRate(nominal_flow) unless nominal_flow.nil?
        hx.setSupplyAirOutletTemperatureControl(spec[:sa_temp_ctrl] == true) unless spec[:sa_temp_ctrl].nil? || spec[:hx_type]
        threshold = Quantities.resolve(spec, 'threshold_temp', :temperature)
        hx.setThresholdTemperature(threshold) unless threshold.nil?
        hx.setInitialDefrostTimeFraction(spec[:initial_defrost_time_fraction]) if spec[:initial_defrost_time_fraction]
        hx.setRateofDefrostTimeFractionIncrease(spec[:defrost_time_increase_rate]) if spec[:defrost_time_increase_rate]
        hx
      end

      # The effectiveness keys of a heat exchanger spec, by effectiveness type and air flow fraction.
      HX_EFFECTIVENESS_KEYS = {
        'Sensible Heating' => { 1.0 => :sens_eff_heat_100, 0.75 => :sens_eff_heat_75 },
        'Latent Heating' => { 1.0 => :lat_eff_heat_100, 0.75 => :lat_eff_heat_75 },
        'Sensible Cooling' => { 1.0 => :sens_eff_cool_100, 0.75 => :sens_eff_cool_75 },
        'Latent Cooling' => { 1.0 => :lat_eff_cool_100, 0.75 => :lat_eff_cool_75 }
      }.freeze

      # The fields a spec that names its heat exchanger type configures: type and frost control
      # (each checked against the values OpenStudio accepts), economizer lockout, supply air outlet
      # temperature control, and the effectiveness at 100% and 75% air flow. Effectiveness the spec
      # leaves out entirely takes the historical effectiveness curves.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param spec [Hash] the heat exchanger spec
      # @return [void]
      def self.apply_hx_type_fields(hx, spec)
        klass = OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent
        if klass.heatExchangerTypeValues.include?(spec[:hx_type])
          hx.setHeatExchangerType(spec[:hx_type])
        else
          OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC', "Entered heat exchanger type #{spec[:hx_type]} not a valid type value. Enter one of #{klass.heatExchangerTypeValues}")
        end
        unless spec[:frost_control_type].nil?
          if klass.frostControlTypeValues.include?(spec[:frost_control_type])
            hx.setFrostControlType(spec[:frost_control_type])
          else
            OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC', "Entered heat exchanger frost control type #{spec[:frost_control_type]} not a valid type value. Enter one of #{klass.frostControlTypeValues}")
          end
        end
        hx.setEconomizerLockout(spec[:economizer_lockout]) unless spec[:economizer_lockout].nil?
        hx.setSupplyAirOutletTemperatureControl(spec[:sa_temp_ctrl]) unless spec[:sa_temp_ctrl].nil?

        values = HX_EFFECTIVENESS_KEYS.each_with_object({}) do |(type, by_flow), result|
          given = by_flow.each_with_object({}) { |(flow, key), h| h[flow] = spec[key].to_f unless spec[key].nil? }
          result[type] = given unless given.empty?
        end
        OpenstudioStandards::HVAC.heat_exchanger_air_to_air_set_effectiveness_values(hx, defaults: values.empty?, values: values)
        nil
      end
    end
  end
end
