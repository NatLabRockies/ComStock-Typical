module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilSystemCoolingWaterHXAssist spec (coil_inputs, hx_inputs)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilSystemCoolingWaterHeatExchangerAssisted] the HX-assisted coil system
      def self.build_coil_system_cooling_water_hx_assist(spec, context)
        system = OpenStudio::Model::CoilSystemCoolingWaterHeatExchangerAssisted.new(context.model)
        if spec[:coil_inputs]
          coil = build(symbolize(spec[:coil_inputs]).merge(obj_type: 'CoilCoolingWater'), context)
          checked(system).setCoolingCoil(coil)
        end
        if spec[:hx_inputs]
          hx = build(symbolize(spec[:hx_inputs]).merge(obj_type: 'HeatExchangerAirToAirSensibleAndLatent'), context)
          checked(system).setHeatExchanger(hx)
        end
        system
      end

      # @param spec [Hash] a CoilCoolingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilCoolingWater] the coil (water side connected by apply_common)
      def self.build_coil_cooling_water(spec, context)
        coil = OpenStudio::Model::CoilCoolingWater.new(context.model)
        checked(coil).setHeatExchangerConfiguration('CrossFlow')
        ewt = Quantities.resolve(spec, 'ewt', :temperature)
        if ewt.nil?
          coil.autosizeDesignInletWaterTemperature
        else
          checked(coil).setDesignInletWaterTemperature(ewt)
        end
        eat = Quantities.resolve(spec, 'eat', :temperature)
        checked(coil).setDesignInletAirTemperature(eat) unless eat.nil?
        lat = Quantities.resolve(spec, 'lat', :temperature)
        checked(coil).setDesignOutletAirTemperature(lat) unless lat.nil?
        water_flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        checked(coil).setDesignWaterFlowRate(water_flow) unless water_flow.nil?
        air_flow = Quantities.resolve(spec, 'air_flow', :air_flow)
        checked(coil).setDesignAirFlowRate(air_flow) unless air_flow.nil?
        checked(coil).setDesignInletAirHumidityRatio(spec[:eahr_kgpkg]) if spec[:eahr_kgpkg]
        checked(coil).setDesignOutletAirHumidityRatio(spec[:lahr_kgpkg]) if spec[:lahr_kgpkg]
        coil
      end
    end
  end
end
