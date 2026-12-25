module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:HX
    # Methods to create, modify, and get information about heat exchangers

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
        CheckedSetters.checked(heat_exchanger).send("set#{type_a[0]}Effectivenessat100#{type_a[1]}AirFlow", values_hash[1.0])
        CheckedSetters.checked(heat_exchanger).send("set#{type_a[0]}Effectivenessof#{type_a[1]}AirFlowCurve", lookup_table)
      end

      return heat_exchanger
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a HeatExchangerAirToAirSensibleAndLatent spec. When +hx_type+ is given the
      #   type, frost control, economizer lockout, outlet temperature control and effectiveness tables
      #   are configured (see {apply_hx_type_fields}); flow, defrost timing and availability apply either way.
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      def self.build_hx_air_to_air(spec, context)
        hx = OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent.new(context.model)
        # Named first: the effectiveness tables are named after the heat exchanger.
        hx.setName(spec[:name]) if spec[:name]
        apply_hx_type_fields(hx, spec, context) if spec[:hx_type]
        apply_hx_settings(hx, spec)
        hx
      end

      # Change a heat exchanger the model has. Its effectiveness is not one of the settings that can be
      # changed: it is in tables, which other heat exchangers may have too.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param spec [Hash] what to change
      # @return [void]
      def self.change_hx_air_to_air(hx, spec)
        apply_hx_type_and_controls(hx, spec)
        apply_hx_settings(hx, spec)
      end

      # The power, air flow and defrost settings of a heat exchanger spec, whether or not it names a type.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param spec [Hash] the heat exchanger spec
      # @return [void]
      def self.apply_hx_settings(hx, spec)
        nominal_flow = Quantities.resolve(spec, 'nom_flow', :air_flow)
        checked(hx).setNominalSupplyAirFlowRate(nominal_flow) unless nominal_flow.nil?
        checked(hx).setNominalElectricPower(spec[:nom_elec_power_w]) unless spec[:nom_elec_power_w].nil?
        checked(hx).setSupplyAirOutletTemperatureControl(spec[:sa_temp_ctrl] == true) unless spec[:sa_temp_ctrl].nil? || spec[:hx_type]
        threshold = Quantities.resolve(spec, 'threshold_temp', :temperature)
        checked(hx).setThresholdTemperature(threshold) unless threshold.nil?
        checked(hx).setInitialDefrostTimeFraction(spec[:initial_defrost_time_fraction]) if spec[:initial_defrost_time_fraction]
        checked(hx).setRateofDefrostTimeFractionIncrease(spec[:defrost_time_increase_rate]) if spec[:defrost_time_increase_rate]
        nil
      end

      # The effectiveness keys of a heat exchanger spec, by effectiveness type and air flow fraction.
      HX_EFFECTIVENESS_KEYS = {
        'Sensible Heating' => { 1.0 => :sens_eff_heat_100, 0.75 => :sens_eff_heat_75 },
        'Latent Heating' => { 1.0 => :lat_eff_heat_100, 0.75 => :lat_eff_heat_75 },
        'Sensible Cooling' => { 1.0 => :sens_eff_cool_100, 0.75 => :sens_eff_cool_75 },
        'Latent Cooling' => { 1.0 => :lat_eff_cool_100, 0.75 => :lat_eff_cool_75 }
      }.freeze

      # The keys that give the effectiveness at any air flow, over that at 100%, by effectiveness type.
      HX_EFFECTIVENESS_CURVE_KEYS = {
        'Sensible Heating' => :sens_eff_heat_ff, 'Latent Heating' => :lat_eff_heat_ff,
        'Sensible Cooling' => :sens_eff_cool_ff, 'Latent Cooling' => :lat_eff_cool_ff
      }.freeze

      # The fields a spec that names its heat exchanger type configures: type and frost control
      # (a value OpenStudio does not accept raises), economizer lockout, supply air outlet
      # temperature control, and the effectiveness at 100% and 75% air flow, with the air flow it is
      # held above, or at 100% with a curve of air flow. Effectiveness the spec leaves out entirely takes
      # the historical effectiveness curves.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param spec [Hash] the heat exchanger spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_hx_type_fields(hx, spec, context)
        apply_hx_type_and_controls(hx, spec)
        curves = HX_EFFECTIVENESS_CURVE_KEYS.reject { |_, key| spec[key].nil? }
        apply_hx_effectiveness_curves(hx, spec, curves, context)
        values = HX_EFFECTIVENESS_KEYS.reject { |type, _| curves.key?(type) }.each_with_object({}) do |(type, by_flow), result|
          given = by_flow.each_with_object({}) { |(flow, key), h| h[flow] = spec[key].to_f unless spec[key].nil? }
          result[type] = given unless given.empty?
        end
        unless OpenstudioStandards::HVAC.heat_exchanger_air_to_air_set_effectiveness_values(hx, defaults: values.empty? && curves.empty?, values: values)
          raise ArgumentError, "heat exchanger '#{spec[:name]}': each effectiveness given needs its value at 100% flow"
        end
        limit_hx_effectiveness_flow(hx, spec[:eff_max_flow_frac]) unless spec[:eff_max_flow_frac].nil?
        nil
      end

      # Set effectiveness that is given at 100% air flow with a curve for other air flows.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param spec [Hash] the heat exchanger spec
      # @param curves [Hash{String=>Symbol}] the keys of the curves the spec gives, by effectiveness type
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when the value at 100% is not given, or a key a curve leaves nothing to do for is
      def self.apply_hx_effectiveness_curves(hx, spec, curves, context)
        curves.each do |type, key|
          full, part = HX_EFFECTIVENESS_KEYS[type].values_at(1.0, 0.75)
          raise ArgumentError, "heat exchanger '#{spec[:name]}': '#{key}' needs '#{full}'" if spec[full].nil?
          raise ArgumentError, "heat exchanger '#{spec[:name]}': give '#{key}' or '#{part}', not both" unless spec[part].nil?
          raise ArgumentError, "heat exchanger '#{spec[:name]}': '#{key}' has its own limits, so 'eff_max_flow_frac' does not go with it" unless spec[:eff_max_flow_frac].nil?

          kind, mode = type.split
          checked(hx, full.to_s).public_send("set#{kind}Effectivenessat100#{mode}AirFlow", spec[full])
          checked(hx, key.to_s).public_send("set#{kind}Effectivenessof#{mode}AirFlowCurve", context.curve(spec[key]))
        end
        nil
      end

      # The type, frost control, economizer lockout and supply air outlet temperature control that a
      # heat exchanger spec states.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param spec [Hash] the heat exchanger spec
      # @return [void]
      def self.apply_hx_type_and_controls(hx, spec)
        klass = OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent
        unless spec[:hx_type].nil?
          checked(hx, 'hx_type', hint: "one of #{klass.heatExchangerTypeValues.join(', ')}").setHeatExchangerType(spec[:hx_type])
        end
        unless spec[:frost_control_type].nil?
          checked(hx, 'frost_control_type', hint: "one of #{klass.frostControlTypeValues.join(', ')}").setFrostControlType(spec[:frost_control_type])
        end
        checked(hx).setEconomizerLockout(spec[:economizer_lockout]) unless spec[:economizer_lockout].nil?
        checked(hx).setSupplyAirOutletTemperatureControl(spec[:sa_temp_ctrl]) unless spec[:sa_temp_ctrl].nil?
        nil
      end

      # Keep the effectiveness of a heat exchanger at higher air flows at what it is at the given one.
      # EnergyPlus holds the value of a table outside the limits of its independent variable.
      #
      # @param hx [OpenStudio::Model::HeatExchangerAirToAirSensibleAndLatent] the heat exchanger
      # @param max_flow_frac [Float] fraction of the nominal air flow, at least 1
      # @return [void]
      def self.limit_hx_effectiveness_flow(hx, max_flow_frac)
        raise ArgumentError, "heat exchanger '#{hx.name}': 'eff_max_flow_frac' must be at least 1, not #{max_flow_frac}" if max_flow_frac < 1

        curves = [hx.sensibleEffectivenessofHeatingAirFlowCurve, hx.latentEffectivenessofHeatingAirFlowCurve,
                  hx.sensibleEffectivenessofCoolingAirFlowCurve, hx.latentEffectivenessofCoolingAirFlowCurve]
        curves.select(&:is_initialized).each do |curve|
          curve.get.to_TableLookup.get.independentVariables.each { |variable| checked(variable, 'eff_max_flow_frac').setMaximumValue(max_flow_frac) }
        end
        nil
      end
    end
  end
end
