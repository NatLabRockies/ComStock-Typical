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
        checked(coil, stated: false).setHeatExchangerConfiguration('CrossFlow')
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
        apply_cooling_water_capacity(coil, spec, context)
        air_flow = Quantities.resolve(spec, 'air_flow', :air_flow)
        checked(coil).setDesignAirFlowRate(air_flow) unless air_flow.nil?
        checked(coil).setDesignInletAirHumidityRatio(spec[:eahr_kgpkg]) if spec[:eahr_kgpkg]
        checked(coil).setDesignOutletAirHumidityRatio(spec[:lahr_kgpkg]) if spec[:lahr_kgpkg]
        coil
      end

      # The heat a cubic metre of water carries per kelvin (J/m3-K): 1000 kg/m3 at 4186 J/kg-K. It
      # is the rule a capacity is stated by, flow in gpm = Btu/h / (500 x the rise in F).
      WATER_VOLUMETRIC_HEAT_CAPACITY = 1000.0 * 4186.0

      # Give a chilled water coil its stated capacity.
      #
      # The EnergyPlus coil has no capacity input. It is described by its design flows and
      # temperatures. A stated capacity is set as the design water flow that carries it at the
      # design water temperature rise, which is the coil's own (lwt less ewt) when the spec gives
      # both, and otherwise the design temperature difference of the loop. That is the most
      # chilled water the coil's control valve lets through. The air side is left as the spec
      # gives it, or to be sized.
      #
      # It is not a cap on the heat the coil takes up. Asked for more, the EnergyPlus coil takes it
      # at a larger water temperature rise: an air handler coil stated at 220 kW, 37 % of the load
      # its air side was sized to, peaked at 379 kW in a July week, against 385 kW with nothing
      # stated. The same coil given its air side at a rating point as well (EnergyPlus then reports
      # its capacity as the 220 kW) peaked at 345 kW.
      #
      # @param coil [OpenStudio::Model::CoilCoolingWater] the coil
      # @param spec [Hash] a CoilCoolingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when the spec gives a water flow too, or nothing to take the rise from
      def self.apply_cooling_water_capacity(coil, spec, context)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        return if capacity.nil?

        label = "CoilCoolingWater '#{spec[:name]}'"
        unless Quantities.resolve(spec, 'water_flow', :water_flow).nil?
          raise ArgumentError, "#{label} gives a capacity and a water_flow: the capacity is set as the design water flow, so give one of them"
        end

        rise = cooling_water_rise(spec, context, label)
        checked(coil, 'capacity').setDesignWaterFlowRate(capacity / (WATER_VOLUMETRIC_HEAT_CAPACITY * rise))
        nil
      end

      # The design water temperature rise of a chilled water coil (K).
      #
      # @param spec [Hash] a CoilCoolingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param label [String] the coil, for messages
      # @return [Float] lwt less ewt, or the loop's design temperature difference
      # @raise [ArgumentError] when neither gives a rise above zero
      def self.cooling_water_rise(spec, context, label)
        ewt = Quantities.resolve(spec, 'ewt', :temperature)
        lwt = Quantities.resolve(spec, 'lwt', :temperature)
        rise = if ewt && lwt
                 lwt - ewt
               elsif spec[:plant_loop_name]
                 context.plant_loop(spec[:plant_loop_name]).sizingPlant.loopDesignTemperatureDifference
               else
                 raise ArgumentError, "#{label}: a capacity needs the water temperature rise it is stated at, from ewt and lwt or from the loop of plant_loop_name"
               end
        raise ArgumentError, "#{label}: the water temperature rise its capacity is stated at is #{rise.round(2)} K, and must be above zero" unless rise.positive?

        rise
      end
    end
  end
end
