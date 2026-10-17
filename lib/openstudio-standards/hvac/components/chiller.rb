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
        # The single-argument constructor supplies default performance curves.
        chiller = OpenStudio::Model::ChillerElectricEIR.new(context.model)
        chiller.setReferenceCOP(spec[:cop]) if spec[:cop]
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        chiller.setReferenceCapacity(capacity) unless capacity.nil?
        leaving_chw = Quantities.resolve(spec, 'leaving_chw_temp', :temperature)
        chiller.setReferenceLeavingChilledWaterTemperature(leaving_chw) unless leaving_chw.nil?
        entering_cw = Quantities.resolve(spec, 'entering_cw_temp', :temperature)
        chiller.setReferenceEnteringCondenserFluidTemperature(entering_cw) unless entering_cw.nil?
        chw_flow = Quantities.resolve(spec, 'chw_flow', :water_flow)
        chiller.setReferenceChilledWaterFlowRate(chw_flow) unless chw_flow.nil?
        cw_flow = Quantities.resolve(spec, 'cw_flow', :water_flow)
        chiller.setReferenceCondenserFluidFlowRate(cw_flow) unless cw_flow.nil?
        lower_limit = Quantities.resolve(spec, 'leaving_chw_lower_limit', :temperature)
        chiller.setLeavingChilledWaterLowerTemperatureLimit(lower_limit) unless lower_limit.nil?
        chiller.setMinimumPartLoadRatio(spec[:min_plr]) if spec[:min_plr]
        chiller.setMaximumPartLoadRatio(spec[:max_plr]) if spec[:max_plr]
        chiller.setOptimumPartLoadRatio(spec[:opt_plr]) if spec[:opt_plr]
        chiller.setMinimumUnloadingRatio(spec[:min_unloading_ratio]) if spec[:min_unloading_ratio]
        chiller.setChillerFlowMode(spec[:flow_mode]) if spec[:flow_mode]
        chiller.setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        condenser_type = spec[:condenser_type] || (spec[:condenser_loop_name] ? 'WaterCooled' : 'AirCooled')
        chiller.setCondenserType(condenser_type)
        chiller
      end
    end
  end
end
