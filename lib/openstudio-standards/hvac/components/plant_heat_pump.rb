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
        heat_pump.setReferenceCoefficientofPerformance(spec[:cop]) if spec[:cop]
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        heat_pump.setReferenceCapacity(capacity) unless capacity.nil?
        heat_pump.setCondenserType(spec[:condenser_type]) if spec[:condenser_type] && heat_pump.respond_to?(:setCondenserType)
        heat_pump
      end

      # @return [OpenStudio::Model::ModelObject] the water-to-water equation-fit heat pump
      def self.build_hp_water_to_water(spec, context)
        cooling = spec[:obj_type] == 'HeatPumpWaterToWaterEquationFitCooling'
        heat_pump = cooling ? OpenStudio::Model::HeatPumpWaterToWaterEquationFitCooling.new(context.model) : OpenStudio::Model::HeatPumpWaterToWaterEquationFitHeating.new(context.model)
        load_flow = Quantities.resolve(spec, 'ref_load_flow', :water_flow)
        heat_pump.setReferenceLoadSideFlowRate(load_flow) unless load_flow.nil?
        source_flow = Quantities.resolve(spec, 'ref_src_flow', :water_flow)
        heat_pump.setReferenceSourceSideFlowRate(source_flow) unless source_flow.nil?
        capacity = Quantities.resolve(spec, 'ref_cap', :capacity)
        unless capacity.nil?
          cooling ? heat_pump.setRatedCoolingCapacity(capacity) : heat_pump.setRatedHeatingCapacity(capacity)
        end
        heat_pump
      end
    end
  end
end
