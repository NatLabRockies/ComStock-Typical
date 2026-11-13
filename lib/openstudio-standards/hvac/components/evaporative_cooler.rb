module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:EvaporativeCooler
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::EvaporativeCoolerDirectResearchSpecial] the cooler
      def self.build_evaporative_cooler_direct(spec, context)
        cooler = OpenStudio::Model::EvaporativeCoolerDirectResearchSpecial.new(context.model, context.model.alwaysOnDiscreteSchedule)
        checked(cooler).setCoolerDesignEffectiveness(spec[:design_effectiveness]) if spec[:design_effectiveness]
        checked(cooler).setRecirculatingWaterPumpPowerConsumption(spec[:water_pump_power_w]) if spec[:water_pump_power_w]
        checked(cooler).setWaterPumpPowerSizingFactor(spec[:water_pump_power_sizing_factor]) if spec[:water_pump_power_sizing_factor]
        checked(cooler).setBlowdownConcentrationRatio(spec[:blowdown_concentration_ratio]) if spec[:blowdown_concentration_ratio]
        cooler.autosizePrimaryAirDesignFlowRate if spec[:autosize_primary_air]
        cooler.autosizeRecirculatingWaterPumpPowerConsumption if spec[:autosize_water_pump]
        cooler
      end
    end
  end
end
