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
        apply_coil_heating_water(OpenStudio::Model::CoilHeatingWater.new(context.model), spec, context)
      end

      # Apply what a spec states of a hot-water coil. What it leaves out stays as it is, except the
      # rated water temperatures of a coil whose spec names its loop, which are then the loop's.
      #
      # @param coil [OpenStudio::Model::CoilHeatingWater] the coil, new or already in the model
      # @param spec [Hash] a CoilHeatingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingWater] the coil
      def self.apply_coil_heating_water(coil, spec, context)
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
        ua = spec[:ua_si] || (spec[:ua_ip] && OpenStudio.convert(spec[:ua_ip], 'Btu/hr*R', 'W/K').get)
        checked(coil).setUFactorTimesAreaValue(ua) if ua
        use_heating_coil_flow_and_ua(coil) if (water_flow || ua) && capacity.nil?
        apply_heating_coil_water_capacity(coil, capacity, water_flow, ua) unless capacity.nil?
        coil
      end

      # Change a hot-water coil of the model: what {apply_coil_heating_water} applies, and the tolerance
      # of the controller it has when it is on a loop. A new coil gets that once it is connected.
      #
      # @param coil [OpenStudio::Model::CoilHeatingWater] the coil
      # @param spec [Hash] a CoilHeatingWater spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingWater] the coil
      # @raise [ArgumentError] on a tolerance for a coil with no controller
      def self.change_coil_heating_water(coil, spec, context)
        apply_coil_heating_water(coil, spec, context)
        tolerance = spec[:controller_convergence_tolerance]
        return coil if tolerance.nil?

        controller = coil.controllerWaterCoil
        raise ArgumentError, "coil '#{coil.nameString}' has no controller for controller_convergence_tolerance" if controller.empty?

        checked(controller.get).setControllerConvergenceTolerance(tolerance)
        coil
      end

      # Have EnergyPlus read the UA and the water flow of a coil, as it does those of a new one. A coil
      # that was given by its capacity ignores both until its performance input method says so; its
      # capacity is then no longer read, nor a value a standard has to keep.
      #
      # @param coil [OpenStudio::Model::CoilHeatingWater] the coil
      # @return [void]
      def self.use_heating_coil_flow_and_ua(coil)
        return if coil.performanceInputMethod != 'NominalCapacity'

        checked(coil, stated: false).setPerformanceInputMethod('UFactorTimesAreaAndDesignWaterFlowRate')
        coil.autosizeRatedCapacity
        StatedValues.forget(coil, ['setRatedCapacity'])
        nil
      end

      # Give a hot-water coil its capacity. EnergyPlus reads the rated capacity only under the
      # NominalCapacity performance input method, where it derives the coil's UA and water flow from
      # the capacity at the rated temperatures. Under the other method, the object's default, it sizes
      # the coil itself and ignores the capacity; under this one it ignores a UA and a water flow, so
      # a spec that gives either beside a capacity is refused.
      #
      # @param coil [OpenStudio::Model::CoilHeatingWater] the coil
      # @param capacity [Float] rated capacity (W)
      # @param water_flow [Float, nil] the maximum water flow the spec gives (m3/s)
      # @param ua [Float, nil] the UA the spec gives (W/K)
      # @return [void]
      # @raise [ArgumentError] when the spec also gives a water flow or a UA
      def self.apply_heating_coil_water_capacity(coil, capacity, water_flow, ua)
        beside = { 'water_flow' => water_flow, 'ua' => ua }.reject { |_, value| value.nil? }.keys
        unless beside.empty?
          raise ArgumentError, "a CoilHeatingWater takes capacity or #{beside.join(' and ')}, not both: with a capacity, " \
                               'EnergyPlus derives the UA and the water flow from it and ignores the ones given'
        end

        checked(coil, 'capacity').setPerformanceInputMethod('NominalCapacity')
        checked(coil, 'capacity').setRatedCapacity(capacity)
        nil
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

      # A steam coil, as the hot water coil that stands in for it. OpenStudio has no steam coil, so
      # the model holds this coil on the hot water equivalent of its steam loop, and the EnergyPlus
      # input takes Coil:Heating:Steam in its place (see EnergyPlusObjects). A stated capacity is the
      # stand-in's rated capacity, from which the steam flow is derived.
      #
      # @param spec [Hash] a CoilHeatingSteam spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::CoilHeatingWater] the stand-in, tagged (water side connected by
      #   apply_common)
      def self.build_coil_heating_steam(spec, context)
        coil = OpenStudio::Model::CoilHeatingWater.new(context.model)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        apply_heating_coil_water_capacity(coil, capacity, nil, nil) unless capacity.nil?
        EnergyPlusObjects.tag_stand_in(coil, 'Coil:Heating:Steam',
                                       subcooling_k: Quantities.resolve(spec, 'subcooling', :temperature_difference),
                                       loop_subcooling_k: Quantities.resolve(spec, 'loop_subcooling', :temperature_difference))
        coil
      end
    end
  end
end
