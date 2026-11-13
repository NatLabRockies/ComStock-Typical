module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Coil
    # Methods to create, modify, and get information about HVAC coil objects

    # Creator factory builders for this component (see creator/component_factory.rb): each builds
    # the object from a component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] a CoilHeatingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingWater] the coil (water side connected by apply_common)
      def self.build_coil_heating_water(spec, context)
        coil = OpenStudio::Model::CoilHeatingWater.new(context.model)
        ewt, lwt = heating_coil_water_temperatures(spec, context)
        checked(coil).setRatedInletWaterTemperature(ewt) unless ewt.nil?
        checked(coil).setRatedOutletWaterTemperature(lwt) unless lwt.nil?
        eat = Quantities.resolve(spec, 'eat', :temperature)
        checked(coil).setRatedInletAirTemperature(eat) unless eat.nil?
        lat = Quantities.resolve(spec, 'lat', :temperature)
        checked(coil).setRatedOutletAirTemperature(lat) unless lat.nil?
        water_flow = Quantities.resolve(spec, 'water_flow', :water_flow)
        checked(coil).setMaximumWaterFlowRate(water_flow) unless water_flow.nil?
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        checked(coil).setRatedCapacity(capacity) unless capacity.nil?
        ua = spec[:ua_si] || (spec[:ua_ip] && OpenStudio.convert(spec[:ua_ip], 'Btu/hr*R', 'W/K').get)
        checked(coil).setUFactorTimesAreaValue(ua) if ua
        coil
      end

      # The rated entering and leaving water temperatures of a hot-water coil: as given, else the
      # serving loop's design exit temperature and that less the loop design temperature difference.
      #
      # @param spec [Hash] a CoilHeatingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array(Float, Float)] entering and leaving water temperatures (C), either nil when
      #   neither the spec nor a loop supplies it
      def self.heating_coil_water_temperatures(spec, context)
        ewt = Quantities.resolve(spec, 'ewt', :temperature)
        lwt = Quantities.resolve(spec, 'lwt', :temperature)
        return [ewt, lwt] if ewt && lwt

        loop = spec[:plant_loop_name] && context.plant_loop(spec[:plant_loop_name])
        return [ewt, lwt] unless loop

        sizing = loop.sizingPlant
        ewt ||= sizing.designLoopExitTemperature
        lwt ||= ewt - sizing.loopDesignTemperatureDifference
        [ewt, lwt]
      end
    end
  end
end
