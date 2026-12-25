module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:PlantHeatPump
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::ModelObject] the plant-loop EIR heat pump
      def self.build_hp_plant_loop_eir(spec, context)
        heat_pump = spec[:obj_type] == 'HeatPumpPlantLoopEIRHeating' ? OpenStudio::Model::HeatPumpPlantLoopEIRHeating.new(context.model) : OpenStudio::Model::HeatPumpPlantLoopEIRCooling.new(context.model)
        # a curve_type names a packaged curve set (none is packaged for these heat pumps at present); the
        # spec's own curves override it
        apply_curve_type(heat_pump, spec, context)
        checked(heat_pump, 'cap_ft').setCapacityModifierFunctionofTemperatureCurve(context.curve(spec[:cap_ft])) if spec[:cap_ft]
        checked(heat_pump, 'eir_ft').setElectricInputtoOutputRatioModifierFunctionofTemperatureCurve(context.curve(spec[:eir_ft])) if spec[:eir_ft]
        checked(heat_pump, 'eir_fplr').setElectricInputtoOutputRatioModifierFunctionofPartLoadRatioCurve(context.curve(spec[:eir_fplr])) if spec[:eir_fplr]
        checked(heat_pump).setFlowMode(spec[:flow_mode]) if spec[:flow_mode]
        checked(heat_pump).setReferenceCoefficientofPerformance(spec[:cop]) if spec[:cop]
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        checked(heat_pump).setReferenceCapacity(capacity) unless capacity.nil?
        checked(heat_pump).setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        load_flow = Quantities.resolve(spec, 'load_flow', :water_flow)
        checked(heat_pump).setLoadSideReferenceFlowRate(load_flow) unless load_flow.nil?
        # the source side of an air source heat pump is outdoor air
        source_flow = Quantities.resolve(spec, 'source_flow', :water_flow)
        checked(heat_pump).setSourceSideReferenceFlowRate(source_flow) unless source_flow.nil?
        # A heat pump is water source exactly when it is on a condenser loop: OpenStudio refuses
        # WaterSource on one that is not, and connecting it (condenser_loop_name, after this builder)
        # sets WaterSource itself. So a spec whose type and loop disagree is refused.
        if spec[:condenser_type] && (spec[:condenser_type] == 'WaterSource') != !spec[:condenser_loop_name].nil?
          needs = spec[:condenser_loop_name] ? 'cannot have' : 'needs'
          raise ArgumentError, "heat pump '#{spec[:name]}': condenser_type '#{spec[:condenser_type]}' #{needs} a condenser_loop_name"
        end
        if spec[:condenser_inlet_components] && spec[:condenser_loop_name].nil?
          raise ArgumentError, "heat pump '#{spec[:name]}': condenser_inlet_components needs a condenser_loop_name, the loop they are on"
        end
        if spec[:condenser_type] && spec[:condenser_type] != 'WaterSource' && heat_pump.respond_to?(:setCondenserType)
          checked(heat_pump, 'condenser_type').setCondenserType(spec[:condenser_type])
        end
        heat_pump
      end

      # @return [OpenStudio::Model::ModelObject] the water-to-water equation-fit heat pump
      def self.build_hp_water_to_water(spec, context)
        cooling = spec[:obj_type] == 'HeatPumpWaterToWaterEquationFitCooling'
        heat_pump = cooling ? OpenStudio::Model::HeatPumpWaterToWaterEquationFitCooling.new(context.model) : OpenStudio::Model::HeatPumpWaterToWaterEquationFitHeating.new(context.model)
        apply_curve_type(heat_pump, spec, context)
        load_flow = Quantities.resolve(spec, 'ref_load_flow', :water_flow)
        checked(heat_pump).setReferenceLoadSideFlowRate(load_flow) unless load_flow.nil?
        source_flow = Quantities.resolve(spec, 'ref_src_flow', :water_flow)
        checked(heat_pump).setReferenceSourceSideFlowRate(source_flow) unless source_flow.nil?
        capacity = Quantities.resolve(spec, 'ref_cap', :capacity)
        unless capacity.nil?
          cooling ? checked(heat_pump).setRatedCoolingCapacity(capacity) : checked(heat_pump).setRatedHeatingCapacity(capacity)
        end
        if spec[:ref_power_w]
          cooling ? checked(heat_pump).setRatedCoolingPowerConsumption(spec[:ref_power_w]) : checked(heat_pump).setRatedHeatingPowerConsumption(spec[:ref_power_w])
        end
        heat_pump
      end
    end
  end
end
