module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Boiler
    # Methods to create, modify, and get information about boilers

    # Return the capacity in W of a BoilerHotWater
    #
    # @param boiler_hot_water [OpenStudio::Model::BoilerHotWater] hot water boiler object
    # @return [Double] capacity in W
    def self.boiler_hot_water_get_capacity(boiler_hot_water)
      capacity_w = nil
      if boiler_hot_water.nominalCapacity.is_initialized
        capacity_w = boiler_hot_water.nominalCapacity.get
      elsif boiler_hot_water.autosizedNominalCapacity.is_initialized
        capacity_w = boiler_hot_water.autosizedNominalCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.boiler_hot_water', "For #{boiler_hot_water.name} capacity is not available.")
        return capacity_w
      end

      return capacity_w
    end

    # Return the design water flow rate in m^3/s of a BoilerHotWater
    #
    # @param boiler_hot_water [OpenStudio::Model::BoilerHotWater] hot water boiler object
    # @return [Double] design water flow rate in m^3/s
    def self.boiler_hot_water_get_water_flow_rate(boiler_hot_water)
      design_water_flow_rate_m3_per_s = nil
      if boiler_hot_water.designWaterFlowRate.is_initialized
        design_water_flow_rate_m3_per_s = boiler_hot_water.designWaterFlowRate.get
      elsif boiler_hot_water.autosizedDesignWaterFlowRate.is_initialized
        design_water_flow_rate_m3_per_s = boiler_hot_water.autosizedDesignWaterFlowRate.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.boiler_hot_water', "For #{boiler_hot_water.name} design water flow rate is not available.")
        return design_water_flow_rate_m3_per_s
      end

      return design_water_flow_rate_m3_per_s
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # Defaults applied to a boiler spec that leaves a key out.
      BOILER_DEFAULTS = {
        name: 'Boiler', fuel_type: 'NaturalGas', eff: 0.80,
        flow_mode: 'LeavingSetpointModulated', outlet_temp_limit_f: 203.0,
        min_plr: 0.0, max_plr: 1.2, opt_plr: 1.0
      }.freeze

      # @param spec [Hash] a BoilerHotWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::BoilerHotWater] the boiler (the BoilerHotWater default curves)
      # @note A condensing boiler (type 'Condensing') takes the 'EnteringBoiler' efficiency curve
      #   evaluation variable unless the spec says otherwise, but keeps the 0.80 default efficiency: give
      #   eff for a condensing boiler. There is no draft type or design leaving temperature key: a
      #   boiler has no draft field, and OpenStudio 3.0 removed its design outlet temperature.
      def self.build_boiler_hot_water(spec, context)
        boiler = OpenStudio::Model::BoilerHotWater.new(context.model)
        boiler.setName(spec[:name] || BOILER_DEFAULTS[:name])
        checked(boiler, stated: false).setFuelType(BOILER_DEFAULTS[:fuel_type])
        checked(boiler, stated: false).setNominalThermalEfficiency(BOILER_DEFAULTS[:eff])
        checked(boiler, stated: false).setEfficiencyCurveTemperatureEvaluationVariable('LeavingBoiler')
        checked(boiler, stated: false).setBoilerFlowMode(BOILER_DEFAULTS[:flow_mode])
        checked(boiler, stated: false).setWaterOutletUpperTemperatureLimit(OpenStudio.convert(BOILER_DEFAULTS[:outlet_temp_limit_f], 'F', 'C').get)
        checked(boiler, stated: false).setMinimumPartLoadRatio(BOILER_DEFAULTS[:min_plr])
        checked(boiler, stated: false).setMaximumPartLoadRatio(BOILER_DEFAULTS[:max_plr])
        checked(boiler, stated: false).setOptimumPartLoadRatio(BOILER_DEFAULTS[:opt_plr])
        apply_boiler_hot_water(boiler, spec, context)
      end

      # Apply what a spec states of the performance and the sizing of a boiler, and nothing it leaves out.
      #
      # @param boiler [OpenStudio::Model::BoilerHotWater] the boiler, new or already in the model
      # @param spec [Hash] a BoilerHotWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::BoilerHotWater] the boiler
      def self.apply_boiler_hot_water(boiler, spec, context)
        checked(boiler).setFuelType(boiler_fuel_type(spec[:fuel_type])) if spec[:fuel_type]
        checked(boiler).setNominalThermalEfficiency(spec[:eff]) if spec[:eff]
        checked(boiler, 'eff_curve').setNormalizedBoilerEfficiencyCurve(context.curve(spec[:eff_curve])) if spec[:eff_curve]
        type = choice(spec, :type, %w[HotWater Condensing])
        eval_var = spec[:eff_curve_temp_eval_var] || { 'Condensing' => 'EnteringBoiler', 'HotWater' => 'LeavingBoiler' }[type]
        # HotWater names the usual kind of boiler, which states nothing a standard has to keep
        stated = !spec[:eff_curve_temp_eval_var].nil? || type == 'Condensing'
        checked(boiler, stated: stated).setEfficiencyCurveTemperatureEvaluationVariable(eval_var) if eval_var
        checked(boiler).setBoilerFlowMode(spec[:flow_mode]) if spec[:flow_mode]
        outlet_limit = Quantities.resolve(spec, 'outlet_temp_limit', :temperature)
        checked(boiler).setWaterOutletUpperTemperatureLimit(outlet_limit) unless outlet_limit.nil?
        checked(boiler).setMinimumPartLoadRatio(spec[:min_plr]) unless spec[:min_plr].nil?
        checked(boiler).setMaximumPartLoadRatio(spec[:max_plr]) unless spec[:max_plr].nil?
        checked(boiler).setOptimumPartLoadRatio(spec[:opt_plr]) unless spec[:opt_plr].nil?
        checked(boiler).setSizingFactor(spec[:sizing_factor]) unless spec[:sizing_factor].nil?
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        checked(boiler).setNominalCapacity(capacity) unless capacity.nil?
        flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        checked(boiler).setDesignWaterFlowRate(flow) unless flow.nil?
        boiler
      end

      # The OpenStudio fuel type for a boiler fuel spelling: 'Gas' is natural gas, 'PropaneGas' propane.
      #
      # @param fuel_type [String] the fuel type as given
      # @return [String] the OpenStudio fuel type
      def self.boiler_fuel_type(fuel_type)
        case fuel_type
        when 'Gas' then 'NaturalGas'
        when 'PropaneGas' then 'Propane'
        else fuel_type
        end
      end

      # A steam boiler, as the hot water boiler that stands in for it. OpenStudio cannot hold a steam
      # loop, so the model holds this boiler on a hot water equivalent of the loop, and the
      # EnergyPlus input takes Boiler:Steam in its place (see EnergyPlusObjects). The stand-in holds
      # what a hot water boiler has too (fuel, efficiency, capacity, part load ratios); its tag holds
      # the rest.
      #
      # @param spec [Hash] a BoilerSteam spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::BoilerHotWater] the stand-in, tagged
      def self.build_boiler_steam(spec, context)
        boiler = build_boiler_hot_water(spec, context)
        pressure = spec[:max_operating_pressure_pa]
        pressure ||= OpenStudio.convert(spec[:max_operating_pressure_psig] + 14.696, 'psi', 'Pa').get if spec[:max_operating_pressure_psig]
        coefficients = spec[:fuel_use_plr_coefficients]
        EnergyPlusObjects.tag_stand_in(boiler, 'Boiler:Steam', max_operating_pressure_pa: pressure,
                                                               fuel_use_plr_coefficients: coefficients && coefficients.to_a)
        boiler
      end
    end
  end
end
