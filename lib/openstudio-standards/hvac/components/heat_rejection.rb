module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:HeatRejection
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoolingTowerSingleSpeed] the cooling tower
      def self.build_cooling_tower_single_speed(spec, context)
        tower = OpenStudio::Model::CoolingTowerSingleSpeed.new(context.model)
        tower.setCellControl(spec[:cell_control]) if spec[:cell_control]
        tower.setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        tower.setNumberofCells(spec[:num_cells]) if spec[:num_cells]
        tower
      end

      # @return [OpenStudio::Model::CoolingTowerTwoSpeed] the cooling tower
      def self.build_cooling_tower_two_speed(spec, context)
        tower = OpenStudio::Model::CoolingTowerTwoSpeed.new(context.model)
        tower.setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        tower.setNumberofCells(spec[:num_cells]) if spec[:num_cells]
        tower
      end

      # The design flow rates autosize when the spec omits them, so a cooler carries sized flows
      # rather than the constructor's hard-coded defaults.
      #
      # @return [OpenStudio::Model::FluidCoolerSingleSpeed] the fluid cooler
      def self.build_fluid_cooler_single_speed(spec, context)
        cooler = OpenStudio::Model::FluidCoolerSingleSpeed.new(context.model)
        cooler.setPerformanceInputMethod(spec[:performance_input_method]) if spec[:performance_input_method]
        water = Quantities.resolve(spec, 'design_water_flow', :water_flow)
        water.nil? ? cooler.autosizeDesignWaterFlowRate : cooler.setDesignWaterFlowRate(water)
        air = Quantities.resolve(spec, 'design_air_flow', :air_flow)
        air.nil? ? cooler.autosizeDesignAirFlowRate : cooler.setDesignAirFlowRate(air)
        cooler
      end

      # @return [OpenStudio::Model::FluidCoolerTwoSpeed] the fluid cooler
      def self.build_fluid_cooler_two_speed(spec, context)
        cooler = OpenStudio::Model::FluidCoolerTwoSpeed.new(context.model)
        cooler.setPerformanceInputMethod(spec[:performance_input_method]) if spec[:performance_input_method]
        water = Quantities.resolve(spec, 'design_water_flow', :water_flow)
        water.nil? ? cooler.autosizeDesignWaterFlowRate : cooler.setDesignWaterFlowRate(water)
        high = Quantities.resolve(spec, 'design_high_fan_speed_air_flow', :air_flow)
        high.nil? ? cooler.autosizeHighFanSpeedAirFlowRate : cooler.setHighFanSpeedAirFlowRate(high)
        low = Quantities.resolve(spec, 'design_low_fan_speed_air_flow', :air_flow)
        low.nil? ? cooler.autosizeLowFanSpeedAirFlowRate : cooler.setLowFanSpeedAirFlowRate(low)
        cooler
      end

      # @return [OpenStudio::Model::ModelObject] the evaporative fluid cooler
      def self.build_evaporative_fluid_cooler(spec, context)
        cooler = spec[:obj_type] == 'EvaporativeFluidCoolerTwoSpeed' ? OpenStudio::Model::EvaporativeFluidCoolerTwoSpeed.new(context.model) : OpenStudio::Model::EvaporativeFluidCoolerSingleSpeed.new(context.model)
        cooler.setPerformanceInputMethod(spec[:performance_input_method]) if spec[:performance_input_method]
        spray = Quantities.resolve(spec, 'spray_water_flow', :water_flow)
        cooler.setDesignSprayWaterFlowRate(spray) unless spray.nil?
        cooler
      end

      # @param spec [Hash] a CoolingTowerVariableSpeed spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoolingTowerVariableSpeed] the cooling tower
      def self.build_cooling_tower_variable_speed(spec, context)
        tower = OpenStudio::Model::CoolingTowerVariableSpeed.new(context.model)
        water_flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        tower.setDesignWaterFlowRate(water_flow) unless water_flow.nil?
        air_flow = Quantities.resolve(spec, 'air_flow', :air_flow)
        tower.setDesignAirFlowRate(air_flow) unless air_flow.nil?
        tower.setDesignFanPower(spec[:fan_power_w]) if spec[:fan_power_w]
        # Only the variable-speed tower exposes its design temperatures and part-load fan power.
        range = Quantities.resolve(spec, 'design_range_temp', :temperature_difference)
        tower.setDesignRangeTemperature(range) unless range.nil?
        approach = Quantities.resolve(spec, 'design_approach_temp', :temperature_difference)
        tower.setDesignApproachTemperature(approach) unless approach.nil?
        tower.setFractionofTowerCapacityinFreeConvectionRegime(spec[:free_convection_capacity_frac]) if spec[:free_convection_capacity_frac]
        tower.setFanPowerRatioFunctionofAirFlowRateRatioCurve(context.curve(spec[:fan_power_ratio_curve])) if spec[:fan_power_ratio_curve]
        tower.setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        tower.setNumberofCells(spec[:num_cells]) if spec[:num_cells]
        tower
      end
    end
  end
end
