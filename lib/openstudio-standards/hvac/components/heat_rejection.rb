module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:HeatRejection
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::CoolingTowerSingleSpeed] the cooling tower
      def self.build_cooling_tower_single_speed(spec, context)
        apply_cooling_tower_single_speed(OpenStudio::Model::CoolingTowerSingleSpeed.new(context.model), spec)
      end

      # Apply what a spec states of a single speed cooling tower, and nothing it leaves out.
      #
      # @param tower [OpenStudio::Model::CoolingTowerSingleSpeed] the cooling tower, new or already in the model
      # @param spec [Hash] a CoolingTowerSingleSpeed spec
      # @return [OpenStudio::Model::CoolingTowerSingleSpeed] the cooling tower
      def self.apply_cooling_tower_single_speed(tower, spec)
        checked(tower, 'capacity_control').setCapacityControl(spec[:capacity_control]) if spec[:capacity_control]
        checked(tower, 'cell_control').setCellControl(spec[:cell_control]) if spec[:cell_control]
        checked(tower).setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        checked(tower).setNumberofCells(spec[:num_cells]) if spec[:num_cells]
        tower
      end

      # @return [OpenStudio::Model::CoolingTowerTwoSpeed] the cooling tower
      def self.build_cooling_tower_two_speed(spec, context)
        apply_cooling_tower_two_speed(OpenStudio::Model::CoolingTowerTwoSpeed.new(context.model), spec)
      end

      # Apply what a spec states of a two speed cooling tower, and nothing it leaves out.
      #
      # @param tower [OpenStudio::Model::CoolingTowerTwoSpeed] the cooling tower, new or already in the model
      # @param spec [Hash] a CoolingTowerTwoSpeed spec
      # @return [OpenStudio::Model::CoolingTowerTwoSpeed] the cooling tower
      def self.apply_cooling_tower_two_speed(tower, spec)
        checked(tower).setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        checked(tower).setNumberofCells(spec[:num_cells]) if spec[:num_cells]
        tower
      end

      # The design flow rates autosize when the spec omits them, so a cooler carries sized flows
      # rather than the constructor's hard-coded defaults.
      #
      # @return [OpenStudio::Model::FluidCoolerSingleSpeed] the fluid cooler
      def self.build_fluid_cooler_single_speed(spec, context)
        cooler = OpenStudio::Model::FluidCoolerSingleSpeed.new(context.model)
        checked(cooler).setPerformanceInputMethod(spec[:performance_input_method]) if spec[:performance_input_method]
        water = Quantities.resolve(spec, 'design_water_flow', :water_flow)
        water.nil? ? cooler.autosizeDesignWaterFlowRate : checked(cooler).setDesignWaterFlowRate(water)
        air = Quantities.resolve(spec, 'design_air_flow', :air_flow)
        air.nil? ? cooler.autosizeDesignAirFlowRate : checked(cooler).setDesignAirFlowRate(air)
        cooler
      end

      # @return [OpenStudio::Model::FluidCoolerTwoSpeed] the fluid cooler
      def self.build_fluid_cooler_two_speed(spec, context)
        cooler = OpenStudio::Model::FluidCoolerTwoSpeed.new(context.model)
        checked(cooler).setPerformanceInputMethod(spec[:performance_input_method]) if spec[:performance_input_method]
        water = Quantities.resolve(spec, 'design_water_flow', :water_flow)
        water.nil? ? cooler.autosizeDesignWaterFlowRate : checked(cooler).setDesignWaterFlowRate(water)
        high = Quantities.resolve(spec, 'design_high_fan_speed_air_flow', :air_flow)
        high.nil? ? cooler.autosizeHighFanSpeedAirFlowRate : checked(cooler).setHighFanSpeedAirFlowRate(high)
        low = Quantities.resolve(spec, 'design_low_fan_speed_air_flow', :air_flow)
        low.nil? ? cooler.autosizeLowFanSpeedAirFlowRate : checked(cooler).setLowFanSpeedAirFlowRate(low)
        cooler
      end

      # @return [OpenStudio::Model::ModelObject] the evaporative fluid cooler
      def self.build_evaporative_fluid_cooler(spec, context)
        cooler = spec[:obj_type] == 'EvaporativeFluidCoolerTwoSpeed' ? OpenStudio::Model::EvaporativeFluidCoolerTwoSpeed.new(context.model) : OpenStudio::Model::EvaporativeFluidCoolerSingleSpeed.new(context.model)
        checked(cooler).setPerformanceInputMethod(spec[:performance_input_method]) if spec[:performance_input_method]
        spray = Quantities.resolve(spec, 'spray_water_flow', :water_flow)
        checked(cooler).setDesignSprayWaterFlowRate(spray) unless spray.nil?
        cooler
      end

      # @param spec [Hash] a CoolingTowerVariableSpeed spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoolingTowerVariableSpeed] the cooling tower
      def self.build_cooling_tower_variable_speed(spec, context)
        apply_cooling_tower_variable_speed(OpenStudio::Model::CoolingTowerVariableSpeed.new(context.model), spec, context)
      end

      # Apply what a spec states of a variable speed cooling tower, and nothing it leaves out.
      #
      # @param tower [OpenStudio::Model::CoolingTowerVariableSpeed] the cooling tower, new or already in the model
      # @param spec [Hash] a CoolingTowerVariableSpeed spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoolingTowerVariableSpeed] the cooling tower
      def self.apply_cooling_tower_variable_speed(tower, spec, context)
        water_flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        checked(tower).setDesignWaterFlowRate(water_flow) unless water_flow.nil?
        air_flow = Quantities.resolve(spec, 'air_flow', :air_flow)
        checked(tower).setDesignAirFlowRate(air_flow) unless air_flow.nil?
        checked(tower).setDesignFanPower(spec[:fan_power_w]) if spec[:fan_power_w]
        # Only the variable-speed tower exposes its design temperatures and part-load fan power.
        wet_bulb = Quantities.resolve(spec, 'design_wet_bulb_temp', :temperature)
        checked(tower).setDesignInletAirWetBulbTemperature(wet_bulb) unless wet_bulb.nil?
        range = Quantities.resolve(spec, 'design_range_temp', :temperature_difference)
        checked(tower).setDesignRangeTemperature(range) unless range.nil?
        approach = Quantities.resolve(spec, 'design_approach_temp', :temperature_difference)
        checked(tower).setDesignApproachTemperature(approach) unless approach.nil?
        checked(tower).setFractionofTowerCapacityinFreeConvectionRegime(spec[:free_convection_capacity_frac]) if spec[:free_convection_capacity_frac]
        checked(tower).setFanPowerRatioFunctionofAirFlowRateRatioCurve(context.curve(spec[:fan_power_ratio_curve])) if spec[:fan_power_ratio_curve]
        checked(tower).setSizingFactor(spec[:sizing_factor]) if spec[:sizing_factor]
        checked(tower).setNumberofCells(spec[:num_cells]) if spec[:num_cells]
        tower
      end
    end
  end
end
