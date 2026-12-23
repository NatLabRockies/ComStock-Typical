module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:SteamLoopBuilder
    # Builds a steam loop (a plantLoop spec with fluid_type Steam) as the hot water loop that stands
    # in for it.
    #
    # OpenStudio has a steam boiler and a steam fluid, and nothing that takes steam: no steam coil,
    # no steam radiator, no steam pipe, no condensate pump. A loop given the steam fluid is written
    # to EnergyPlus with water pipes and a water pump, and EnergyPlus refuses it. So the model holds
    # a hot water equivalent: this loop at 180 F with a 20 F difference, a hot water boiler for each
    # steam boiler, a hot water coil for each steam coil, a convective baseboard for each radiator.
    # Each carries a tag saying what it stands for (see {EnergyPlusObjects}), the model runs as it
    # is, and {EnergyPlusObjects.apply} writes the steam objects into the EnergyPlus input.
    module SteamLoopBuilder
      extend CheckedSetters

      # The supply temperature and temperature difference of the hot water equivalent (C, K).
      STAND_IN_SUPPLY_TEMP_C = OpenStudio.convert(180.0, 'F', 'C').get
      STAND_IN_TEMP_DELTA_K = OpenStudio.convert(20.0, 'R', 'K').get

      # The steam temperature when design_info gives none (C): steam at atmospheric pressure.
      DEFAULT_STEAM_TEMP_C = 100.0

      # The head of the condensate pump added to a loop that lists no pump (ft of water).
      CONDENSATE_PUMP_HEAD_FT = 10.0

      # plantLoop keys that say something of a water loop only.
      WATER_ONLY_KEYS = %i[controls glycol_percent common_pipe_sim secondary_loop ground_hx_loop
                           min_loop_temp_f min_loop_temp_c max_loop_temp_f max_loop_temp_c].freeze

      # The sources a steam loop takes.
      SOURCE_TYPES = %w[BoilerSteam DistrictHeatingSteam].freeze
      # The pumps: on a steam loop, any of them is the condensate pump.
      PUMP_TYPES = %w[PumpVariableSpeed PumpConstantSpeed HeaderedPumpsVariableSpeed HeaderedPumpsConstantSpeed].freeze

      # Whether a plantLoop spec is a steam loop.
      #
      # @param spec [Hash] a plantLoop spec
      # @return [Boolean] true for fluid_type Steam or a design_info.loop_type of Steam
      def self.steam?(spec)
        spec[:fluid_type] == 'Steam' || (spec[:design_info] || {})[:loop_type] == 'Steam'
      end

      # Build the hot water loop that stands in for a steam loop, and tag it.
      #
      # @param spec [Hash] a plantLoop spec with fluid_type Steam
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::PlantLoop] the stand-in loop
      # @raise [ArgumentError] for a key or a component a steam loop does not take
      def self.build(spec, context)
        design = spec[:design_info] || {}
        name = spec[:name]
        check(spec, design)

        loop = OpenStudio::Model::PlantLoop.new(context.model)
        context.name_object(loop, name, system: true) if name
        Metadata.record(loop, spec)
        # the remaining sizing and loop keys are the stand-in's as they would be any loop's
        PlantLoopBuilder.apply_sizing(loop, sizing_option: design[:sizing_option], averaging_window: design[:averaging_window],
                                            coincident_sizing_factor_mode: design[:coincident_sizing_factor_mode])
        sizing = loop.sizingPlant
        checked(sizing).setLoopType('Heating')
        checked(sizing).setDesignLoopExitTemperature(STAND_IN_SUPPLY_TEMP_C)
        checked(sizing).setLoopDesignTemperatureDifference(STAND_IN_TEMP_DELTA_K)
        checked(loop).setLoadDistributionScheme(spec[:load_distribution_scheme]) if spec[:load_distribution_scheme]
        (spec[:additional_properties] || {}).each { |key, value| checked(loop.additionalProperties).setFeature(key.to_s, value) }
        PlantLoopBuilder.apply_availability(loop, spec[:availability], context) if spec[:availability]

        steam_temp = Quantities.resolve(design, 'supply_temp', :temperature) || DEFAULT_STEAM_TEMP_C
        EnergyPlusObjects.tag_stand_in(loop, 'PlantLoop', fluid_type: 'Steam', steam_temp_c: steam_temp,
                                                          condensate_subcooling_k: Quantities.resolve(design, 'temp_delta', :temperature_difference))
        PlantLoopBuilder.place_controls(loop, [{ spm_type: 'Scheduled', spm_temp_c: STAND_IN_SUPPLY_TEMP_C }], context)

        inlet = spec[:supply_inlet_components].to_a
        inlet = [{ obj_type: 'PumpVariableSpeed', name: "#{name} Condensate Pump", pump_head_fth2o: CONDENSATE_PUMP_HEAD_FT }] + inlet unless pump?(spec)
        PlantLoopBuilder.place_series_on_node(PlantLoopBuilder.build_all(inlet, context, steam_loop: true), loop.supplyInletNode)
        (spec[:supply_branches] || []).each { |branch| PlantLoopBuilder.place_branch(loop, PlantLoopBuilder.build_all(branch, context, steam_loop: true)) }
        PlantLoopBuilder.place_series_on_node(PlantLoopBuilder.build_all(spec[:supply_outlet_components], context, steam_loop: true), loop.supplyOutletNode)
        PlantLoopBuilder.add_loop_pipes(loop, context, spec[:supply_bypass_name], spec[:demand_bypass_name]) unless spec[:loop_pipes] == false
        OperationSchemes.apply(loop, spec[:operation_schemes], context)
        check_boiler_pressures(loop, steam_temp)

        context.register_plant_loop(loop.name.get, loop)
        loop
      end

      # The saturation pressure of steam (Pa, absolute) at a temperature: the Antoine equation for
      # water from 99 C up, within 1 % of the steam tables over the range of a heating plant.
      #
      # @param temp_c [Float] the steam temperature (C)
      # @return [Float] the pressure (Pa)
      def self.saturation_pressure(temp_c)
        133.322 * (10.0**(8.14019 - (1810.94 / (244.485 + temp_c))))
      end

      # A steam boiler makes steam at the loop's steam temperature, and EnergyPlus reports a severe
      # error at every time step when the pressure of that steam is above the boiler's maximum
      # operating pressure. Refuse the pair here, where the spec keys can be named.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the stand-in loop, with its sources
      # @param steam_temp [Float] the loop's steam temperature (C)
      # @return [void]
      # @raise [ArgumentError] naming the boiler and both pressures
      def self.check_boiler_pressures(loop, steam_temp)
        needed = saturation_pressure(steam_temp)
        loop.supplyComponents.each do |component|
          tag = EnergyPlusObjects.stand_in(component)
          next unless tag && tag['becomes'] == 'Boiler:Steam'

          limit = tag['max_operating_pressure_pa'] || EnergyPlusObjects::DEFAULT_BOILER_PRESSURE_PA
          # the allowance is the equation's own error
          next if limit >= 0.98 * needed

          gauge = ->(pascal) { OpenStudio.convert(pascal, 'Pa', 'psi').get - 14.696 }
          raise ArgumentError, "steam boiler '#{component.nameString}' on '#{loop.nameString}': steam at the loop's #{steam_temp.round(1)} C is at " \
                               "#{gauge.call(needed).round(1)} psig, above the boiler's maximum operating pressure of #{gauge.call(limit).round(1)} psig" \
                               "#{' (the default)' unless tag['max_operating_pressure_pa']}; raise max_operating_pressure_psig or lower design_info.supply_temp"
        end
        nil
      end

      # Refuse what a steam loop cannot be given.
      #
      # @param spec [Hash] the plantLoop spec
      # @param design [Hash] its design_info
      # @return [void]
      # @raise [ArgumentError] naming the loop and the key or component
      def self.check(spec, design)
        name = spec[:name]
        unless spec[:fluid_type] == 'Steam' && design[:loop_type] == 'Steam'
          raise ArgumentError, "plant loop '#{name}': a steam loop has fluid_type Steam and design_info.loop_type Steam, both " \
                               "(fluid_type #{spec[:fluid_type].inspect}, loop_type #{design[:loop_type].inspect})"
        end
        given = WATER_ONLY_KEYS.select { |key| spec.key?(key) }
        unless given.empty?
          raise ArgumentError, "steam loop '#{name}' does not take #{given.join(', ')}: it is held at its steam temperature " \
                               '(design_info.supply_temp), and these are a water loop\'s'
        end
        demand = %i[demand_components demand_inlet_components].select { |key| spec.key?(key) }
        unless demand.empty?
          raise ArgumentError, "steam loop '#{name}' does not take #{demand.join(', ')}: what a steam loop serves is a CoilHeatingSteam " \
                               'or a ZoneHVACBaseboardRadiantConvectiveSteam that names the loop'
        end
        supply = spec[:supply_inlet_components].to_a + spec[:supply_outlet_components].to_a + (spec[:supply_branches] || []).flat_map(&:to_a)
        wrong = supply.map { |component| component[:obj_type].to_s }.reject { |type| (SOURCE_TYPES + PUMP_TYPES).include?(type) }
        return if wrong.empty?

        raise ArgumentError, "steam loop '#{name}' does not take #{wrong.uniq.join(', ')}: its sources are #{SOURCE_TYPES.join(' and ')}, " \
                             'and a pump it lists is its condensate pump'
      end

      # Whether the spec lists a pump for the loop.
      #
      # @param spec [Hash] the plantLoop spec
      # @return [Boolean] true when a supply component is a pump
      def self.pump?(spec)
        supply = spec[:supply_inlet_components].to_a + spec[:supply_outlet_components].to_a + (spec[:supply_branches] || []).flat_map(&:to_a)
        supply.any? { |component| PUMP_TYPES.include?(component[:obj_type].to_s) }
      end
    end
  end
end
