module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Chiller
    # Methods to create, modify, and get information about chillers

    # Return the capacity in W of a ChillerElectricEIR
    #
    # @param chiller_electric_eir [OpenStudio::Model::ChillerElectricEIR] chiller object
    # @return [Double] capacity in W
    def self.chiller_electric_get_capacity(chiller_electric_eir)
      capacity_w = nil
      if chiller_electric_eir.referenceCapacity.is_initialized
        capacity_w = chiller_electric_eir.referenceCapacity.get
      elsif chiller_electric_eir.autosizedReferenceCapacity.is_initialized
        capacity_w = chiller_electric_eir.autosizedReferenceCapacity.get
      else
        OpenStudio.logFree(OpenStudio::Warn, 'openstudio.standards.HVAC.chiller', "For #{chiller_electric_eir.name} capacity is not available.")
        return capacity_w
      end

      return capacity_w
    end

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a ChillerElectricEIR spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ChillerElectricEIR] the chiller (condenser side connected by apply_common)
      def self.build_chiller_electric_eir(spec, context)
        # The single-argument constructor supplies default performance curves; a curve_type replaces
        # them with a packaged set (capacity and EIR of temperature, EIR of part load ratio).
        chiller = apply_chiller_electric_eir(OpenStudio::Model::ChillerElectricEIR.new(context.model), spec, context)
        # A chiller is water cooled exactly when it is on a condenser loop: OpenStudio refuses
        # WaterCooled on a chiller that is not on one, and connecting it (condenser_loop_name, after
        # this builder) sets WaterCooled itself, whatever was set before. So only the other condenser
        # types are set here, and a spec whose type and loop disagree is refused.
        condenser_type = spec[:condenser_type] || (spec[:condenser_loop_name] ? 'WaterCooled' : 'AirCooled')
        if (condenser_type == 'WaterCooled') != !spec[:condenser_loop_name].nil?
          needs = spec[:condenser_loop_name] ? 'cannot have' : 'needs'
          raise ArgumentError, "chiller '#{spec[:name]}': condenser_type '#{condenser_type}' #{needs} a condenser_loop_name"
        end
        checked(chiller, 'condenser_type', stated: !spec[:condenser_type].nil?).setCondenserType(condenser_type) unless condenser_type == 'WaterCooled'
        chiller
      end

      # Apply what a spec states of the performance and the sizing of a chiller, and nothing it leaves out.
      #
      # @param chiller [OpenStudio::Model::ChillerElectricEIR] the chiller, new or already in the model
      # @param spec [Hash] a ChillerElectricEIR spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ChillerElectricEIR] the chiller
      def self.apply_chiller_electric_eir(chiller, spec, context)
        apply_curve_type(chiller, spec, context)
        checked(chiller, 'cap_ft').setCoolingCapacityFunctionOfTemperature(context.curve(spec[:cap_ft])) if spec[:cap_ft]
        checked(chiller, 'eir_ft').setElectricInputToCoolingOutputRatioFunctionOfTemperature(context.curve(spec[:eir_ft])) if spec[:eir_ft]
        checked(chiller, 'eir_fplr').setElectricInputToCoolingOutputRatioFunctionOfPLR(context.curve(spec[:eir_fplr])) if spec[:eir_fplr]
        checked(chiller).setReferenceCOP(spec[:cop]) if spec[:cop]
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        checked(chiller).setReferenceCapacity(capacity) unless capacity.nil?
        leaving_chw = Quantities.resolve(spec, 'leaving_chw_temp', :temperature)
        checked(chiller).setReferenceLeavingChilledWaterTemperature(leaving_chw) unless leaving_chw.nil?
        entering_cw = Quantities.resolve(spec, 'entering_cw_temp', :temperature)
        checked(chiller).setReferenceEnteringCondenserFluidTemperature(entering_cw) unless entering_cw.nil?
        chw_flow = Quantities.resolve(spec, 'chw_flow', :water_flow)
        checked(chiller).setReferenceChilledWaterFlowRate(chw_flow) unless chw_flow.nil?
        cw_flow = Quantities.resolve(spec, 'cw_flow', :water_flow)
        checked(chiller).setReferenceCondenserFluidFlowRate(cw_flow) unless cw_flow.nil?
        lower_limit = Quantities.resolve(spec, 'leaving_chw_lower_limit', :temperature)
        checked(chiller).setLeavingChilledWaterLowerTemperatureLimit(lower_limit) unless lower_limit.nil?
        checked(chiller).setMinimumPartLoadRatio(spec[:min_plr]) if spec[:min_plr]
        checked(chiller).setMaximumPartLoadRatio(spec[:max_plr]) if spec[:max_plr]
        checked(chiller).setOptimumPartLoadRatio(spec[:opt_plr]) if spec[:opt_plr]
        checked(chiller).setMinimumUnloadingRatio(spec[:min_unloading_ratio]) if spec[:min_unloading_ratio]
        checked(chiller).setChillerFlowMode(spec[:flow_mode]) if spec[:flow_mode]
        checked(chiller).setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        chiller
      end
    end
  end
end
