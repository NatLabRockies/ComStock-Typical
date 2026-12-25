module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:RetrofitBuilder
    # Changes the systems a model already has: the +retrofit_info+ section of a creator spec.
    #
    # Each entry is an operation on what a selector selects (see {Selector}), so that one spec fits
    # any building with systems of that kind, whatever they are called:
    #
    #   { "operation": "replace",
    #     "select": { "what": "component", "role": "boiler", "of": { "what": "plant_loop", "role": "hot_water" } },
    #     "with": { "obj_type": "DistrictHeatingWater", "name": "District Heat" } }
    #
    # - +remove+ takes air loops, plant loops and components out.
    # - +replace+ puts components in the place of others: at the same point of a loop, in the same
    #   unit, on the same terminal branch, at the same rank of a zone's equipment.
    # - +add_to+ adds components to an air loop, a plant loop or a zone.
    # - +change+ gives components or spaces other settings and leaves them where they are.
    #
    # Everything is selected before anything is changed, so an operation means the same wherever it
    # stands in the list. The operations then run in listed order, after the spec's new loops are
    # built, which they may use, and before its zone entries, which may use what they leave.
    #
    # What a build that fails had removed cannot be put back, so {HVAC.apply_hvac} builds a spec with
    # retrofits in a copy of the model first and does not start on the model if that fails, unless it is
    # given trial: false.
    module RetrofitBuilder
      extend CheckedSetters

      # The operations.
      OPERATIONS = %w[remove replace add_to change].freeze

      # The keys of every operation.
      COMMON_KEYS = %i[operation select optional metadata].freeze

      # The keys that say what +add_to+ adds, by the kind of object it adds to.
      ADD_KEYS = {
        'air_loop' => %i[supply_components supply_inlet_components oa_components relief_components return_components before after],
        'plant_loop' => %i[supply_components before after supply_inlet_components supply_branches supply_outlet_components demand_components demand_inlet_components],
        'zone' => %i[air_loop_name keep_air_loops air_terminal_info zone_equipment load_distribution zone_sizing humidistat air_path]
      }.freeze

      # What a +replace+ puts one new component (or list) in the place of: each component selected, or
      # all those selected on a loop.
      ONE_PER = %w[component loop].freeze

      # The parts of a unit that can be exchanged: its reader, and the ending of its set and reset methods.
      UNIT_PARTS = { coolingCoil: 'CoolingCoil', heatingCoil: 'HeatingCoil', supplementalHeatingCoil: 'SupplementalHeatingCoil', reheatCoil: 'ReheatCoil',
                     supplyFan: 'SupplyFan', supplyAirFan: 'SupplyAirFan', exhaustAirFan: 'ExhaustAirFan', fan: 'Fan', heatExchanger: 'HeatExchanger' }.freeze

      # The parts a new unit can keep of the one it replaces, as +keep+ names them.
      KEPT_PARTS = { 'cooling_coil' => :coolingCoil, 'heating_coil' => :heatingCoil, 'supplemental_heating_coil' => :supplementalHeatingCoil,
                     'supply_fan' => :supplyFan }.freeze

      # What is on the demand side of a plant loop and is not a load on it.
      NOT_A_LOAD = /\A(?:Node|Connector|Pipe|Pump|HeaderedPumps|Duct|TemperingValve)/.freeze

      # What is on the supply side of a plant loop and neither heats nor cools it.
      NOT_A_SOURCE = NOT_A_LOAD

      # The operation schemes of a plant loop that list the equipment they offer.
      SCHEMES = %i[plantEquipmentOperationHeatingLoad plantEquipmentOperationCoolingLoad primaryPlantEquipmentOperationScheme].freeze

      # The structural errors of a retrofit_info entry.
      #
      # @param entry [Hash] the entry, with symbol keys
      # @return [Array<String>]
      def self.problems(entry)
        return ["operation #{entry[:operation].inspect} is not one of #{OPERATIONS.join(', ')}"] unless OPERATIONS.include?(entry[:operation])
        return ["is missing required key 'select'"] if entry[:select].nil?

        errors = Selector.problems(entry[:select]).map { |problem| "select: #{problem}" }
        return errors unless errors.empty?

        errors + send(:"#{entry[:operation]}_problems", entry, entry[:select][:what])
      end

      # @return [Array<String>]
      def self.remove_problems(entry, what)
        return ["remove takes air loops, plant loops and components; for what a zone has, select components of the zone (role zone_equipment or air_terminal)"] if %w[zone space].include?(what)

        extra_keys(entry, what == 'plant_loop' ? %i[only_unused] : [])
      end
      private_class_method :remove_problems

      # @return [Array<String>]
      def self.replace_problems(entry, what)
        return ["replace takes components; to replace a whole #{what.tr('_', ' ')}, remove it and give the new one in its own section"] unless what == 'component'

        errors = extra_keys(entry, %i[with one_per keep])
        errors << "is missing required key 'with'" if entry[:with].nil? || entry[:with].empty?
        errors << "one_per '#{entry[:one_per]}' is not one of #{ONE_PER.join(', ')}" unless entry[:one_per].nil? || ONE_PER.include?(entry[:one_per])
        keep = entry[:keep]
        errors << "keep is a list of #{KEPT_PARTS.keys.join(', ')}, got #{Metadata.plain(keep).inspect}" unless keep.nil? || (keep.is_a?(Array) && keep.any? && (keep.to_a - KEPT_PARTS.keys).empty?)
        errors
      end
      private_class_method :replace_problems

      # @return [Array<String>]
      def self.add_to_problems(entry, what)
        return ["add_to takes air loops, plant loops and zones; #{what == 'component' ? 'change or replace' : 'change'} a #{what}"] unless ADD_KEYS.key?(what)

        errors = extra_keys(entry, ADD_KEYS[what])
        errors << "adds nothing; give one of #{(ADD_KEYS[what] - %i[before after]).join(', ')}" if (entry.keys & ADD_KEYS[what] - %i[before after]).empty?
        errors << 'gives both before and after' if entry.key?(:before) && entry.key?(:after)
        errors << 'supply_components on a plant loop needs before or after, which say where' if what == 'plant_loop' && entry.key?(:supply_components) && (entry.keys & %i[before after]).empty?
        %i[before after].each do |key|
          next unless entry.key?(key)

          errors << "#{key} places supply_components#{' or oa_components, one or the other' if what == 'air_loop'}" unless (entry.keys & %i[supply_components oa_components]).size == 1
          errors.concat(Selector.problems(entry[key], what: 'component').map { |problem| "#{key}: #{problem}" })
        end
        errors
      end
      private_class_method :add_to_problems

      # @return [Array<String>]
      def self.change_problems(entry, what)
        unless %w[component space].include?(what)
          instead = what == 'zone' ? 'give a zone_info entry' : "give it an entry with existing: true in #{what == 'air_loop' ? 'air_system_info' : 'plant_loop_info'}"
          return ["change takes components and spaces; to change a #{what.tr('_', ' ')}, #{instead}"]
        end
        set = entry[:set]
        return ["is missing required key 'set'"] if set.nil?
        return ["set is an object, got #{set.inspect}"] unless set.is_a?(Hash)

        extra_keys(entry, what == 'space' ? %i[set] : %i[set autosize]) + (what == 'space' ? space_settings_problems(set) : component_settings_problems(set))
      end
      private_class_method :change_problems

      # @return [Array<String>]
      def self.space_settings_problems(set)
        errors = (set.keys - [:outdoor_air]).map { |key| "set: '#{key}' is not a setting of a space (outdoor_air)" }
        outdoor_air = set[:outdoor_air]
        return errors << 'set changes nothing; give outdoor_air' if errors.empty? && (!outdoor_air.is_a?(Hash) || outdoor_air.empty?)
        return errors unless outdoor_air.is_a?(Hash)

        errors + (outdoor_air.keys - SpaceOutdoorAir::KEYS).map { |key| "set.outdoor_air: '#{key}' is not one of its keys (#{SpaceOutdoorAir::KEYS.join(', ')})" }
      end
      private_class_method :space_settings_problems

      # @return [Array<String>]
      def self.component_settings_problems(set)
        return ["set is missing obj_type, the type of the components it is for"] if set[:obj_type].nil?

        changeable = ComponentFactory::COMPONENT_CHANGERS.keys
        return ["set: a #{set[:obj_type]} cannot be changed in place (#{changeable.join(', ')} can); replace it"] unless changeable.include?(set[:obj_type])

        keys = ComponentFactory.changeable_keys(set[:obj_type])
        errors = (set.keys.map(&:to_s) - keys - ['obj_type']).map { |key| "set: '#{key}' of a #{set[:obj_type]} cannot be changed in place (#{keys.join(', ')} can)" }
        errors << "set changes nothing of a #{set[:obj_type]}; give one of #{keys.join(', ')}" if set.keys == [:obj_type]
        errors
      end
      private_class_method :component_settings_problems

      def self.extra_keys(entry, own)
        (entry.keys - COMMON_KEYS - own).map { |key| "'#{key}' is not a key of #{entry[:operation]}#{" on a #{entry[:select][:what].tr('_', ' ')}" if entry[:operation] == 'add_to'} (#{own.join(', ')})" }
      end
      private_class_method :extra_keys

      # Whether a spec changes systems the model has in a way a failed build cannot take back.
      #
      # @param spec [Hash] the spec
      # @return [Boolean]
      def self.retrofit?(spec)
        entries = spec.respond_to?(:peek) ? spec.peek(:retrofit_info) : spec[:retrofit_info]
        !Array(entries).empty?
      end

      # The keys of an entry for an existing loop that put components on it.
      INSERTING_KEYS = %i[waterside_economizer two_pipe].freeze

      # Whether all a spec does is to change settings of what the model has: no component is added,
      # moved or removed, so that nothing has to be made ready for that or looked at after it.
      #
      # @param spec [OpenstudioStandards::HVAC::SpecHash] the spec
      # @return [Boolean]
      def self.settings_only?(spec)
        Validation::SECTION_ORDER.all? do |section|
          Array(spec.peek(section)).all? do |entry|
            next entry.peek(:operation) == 'change' if section == :retrofit_info

            Validation::EXISTING_SECTIONS.include?(section) && entry.peek(:existing) && INSERTING_KEYS.none? { |key| entry.peek(key) }
          end
        end
      end

      # Select everything a spec selects, before anything is built or removed, and make sure that
      # components can be inserted beside those the model has.
      #
      # @param spec [OpenstudioStandards::HVAC::SpecHash] the spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.prepare(spec, context)
        ConnectionPorts.correct(context.model) unless settings_only?(spec)
        Array(spec.peek(:retrofit_info)).each { |entry| context.attempt(entry) { SpecError.at(entry) { selection(entry, context) } } }
        each_loop_selector(spec) do |kind, selector|
          context.attempt(selector) { SpecError.at(selector) { context.selected_loop(selector, kind) } }
        end
        Validation::EXISTING_SECTIONS.each do |section|
          Array(spec.peek(section)).each do |entry|
            next if entry.peek(:select).nil?

            context.attempt(entry) { SpecError.at(entry) { context.selected(entry.peek(:select), Validation::SELECTED_KINDS[section]) } }
          end
        end
        nil
      end

      # Every selector that stands for the name of a loop in a spec.
      #
      # @param node [Object] the spec, or a part of it
      # @yield [kind, selector] 'plant_loop' or 'air_loop', and the selector
      # @return [void]
      def self.each_loop_selector(node, &block)
        case node
        when Array then node.each { |element| each_loop_selector(element, &block) }
        when Hash
          node.each_key do |key|
            next if key == Metadata::KEY

            value = node.respond_to?(:peek) ? node.peek(key) : node[key]
            section = Validation::REFERENCE_KEYS[key]
            if value.is_a?(Hash) && Validation::SELECTED_KINDS.key?(section)
              yield Validation::SELECTED_KINDS[section], value
            else
              each_loop_selector(value, &block)
            end
          end
        end
        nil
      end

      # Carry out one operation.
      #
      # @param entry [Hash] the retrofit_info entry
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when it selects nothing, unless it is +optional+, or cannot be done
      def self.build(entry, context)
        entry = ComponentFactory.deep_symbolize(entry)
        found = selection(entry, context)
        # settled in the selection, and nothing to build from
        entry.values_at(:optional, :metadata)
        Metadata.plain(entry[:metadata]) if entry[:metadata]
        # an operation some buildings have no use for has no effect in one of those, as asked
        Metadata.plain(entry) if found.empty?
        record = { operation: entry[:operation], what: entry[:select][:what], selected: found.map(&:name), removed: [], added: [] }
        context.retrofits << record
        live = found.select { |item| context.model.getObject(item.handle).is_initialized }.map(&:object)
        # what an earlier operation took away with something else is gone, as a remove would have it
        return nil if live.empty? && (found.empty? || entry[:operation] == 'remove')
        raise ArgumentError, "an earlier operation removed all it selects (#{found.map(&:name).join(', ')})" if live.empty?

        Operation.new(entry, live, context, record).run
        nil
      end

      # Change each of the loops an +existing+ entry selects.
      #
      # @param spec [Hash] the entry, with +select+
      # @param kind [String] 'plant_loop' or 'air_loop'
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @yield [loop, copy] changes one loop. When there are several, the copy has the names of the
      #   objects it makes made the loop's own
      # @return [Array<Object>] what the block gives
      # @raise [ArgumentError] when it selects nothing, unless it is +optional+
      def self.each_selected(spec, kind, context)
        found = context.selected(spec[:select], kind)
        optional = spec[:optional]
        raise ArgumentError, "#{context.selector.describe(spec[:select])} selects nothing: #{context.selector.candidates(kind)}. Give optional: true for a loop that some buildings do not have" if found.empty? && !optional

        # a building that has no such loop leaves the rest of the entry without effect, as asked
        Metadata.plain(spec) if found.empty?
        body = spec.reject { |key, _| %i[select optional].include?(key) }
        found.map { |loop| yield loop.object, found.size == 1 ? spec : spec.rewrap(ZoneGroups.named_copy(body, loop.name)) }
      end

      # What an entry selects, found once.
      #
      # @param entry [Hash] the retrofit_info entry
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<OpenstudioStandards::HVAC::BuildContext::Selected>]
      def self.selection(entry, context)
        found = context.selected(entry[:select])
        return found unless found.empty? && !entry[:optional]

        raise ArgumentError, "#{context.selector.describe(entry[:select])} selects nothing: #{context.selector.candidates(entry[:select][:what])}. " \
                             'Give optional: true for an operation that some buildings have no use for'
      end

      # What the operations left behind and what they left without, once the spec is built.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param before [Hash] what {state} gave before the operations
      # @return [void]
      def self.finish(context, before)
        before[:ems].sweep(context)
        model = context.model
        model.getPlantLoops.sort_by(&:nameString).each do |loop|
          next if !before[:sourced].include?(loop.handle.to_s) || sourced?(loop) || loads(loop).empty?

          context.warn("plant loop '#{loop.nameString}' is left with nothing that heats or cools it, and serves #{loads(loop).map(&:nameString).sort.join(', ')}")
        end
        bare = model.getThermalZones.select { |zone| before[:equipped].include?(zone.handle.to_s) && zone.equipment.empty? }
        context.warn("these zones are left without HVAC equipment: #{bare.map(&:nameString).sort.join(', ')}") unless bare.empty?
        nil
      end

      # What {finish} compares with.
      #
      # @param model [OpenStudio::Model::Model] the model before the operations
      # @return [Hash]
      def self.state(model)
        { ems: EmsReferences.new(model),
          sourced: model.getPlantLoops.select { |loop| sourced?(loop) }.to_set { |loop| loop.handle.to_s },
          equipped: model.getThermalZones.reject { |zone| zone.equipment.empty? }.to_set { |zone| zone.handle.to_s } }
      end

      # The equipment on the demand side of a plant loop that uses its water.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @return [Array<OpenStudio::Model::ModelObject>]
      def self.loads(loop)
        loop.demandComponents.reject { |component| SystemRoles.type(component).match?(NOT_A_LOAD) }
      end

      # The equipment on the supply side of a plant loop that heats or cools it.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @return [Array<OpenStudio::Model::ModelObject>]
      def self.sources(loop)
        loop.supplyComponents.reject { |component| SystemRoles.type(component).match?(NOT_A_SOURCE) }
      end

      # @return [Boolean] whether anything heats or cools a plant loop
      def self.sourced?(loop)
        !sources(loop).empty?
      end

      # One operation on what it selected.
      class Operation
        include CheckedSetters

        # @param entry [Hash] the retrofit_info entry
        # @param found [Array<OpenStudio::Model::ModelObject>] what it selects
        # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
        # @param record [Hash] what the operation did, for {BuildContext#retrofits}
        def initialize(entry, found, context, record)
          @entry = entry
          @found = found
          @context = context
          @model = context.model
          @record = record
        end

        # @return [void]
        def run
          case @entry[:operation]
          when 'remove' then remove
          when 'replace' then replace
          when 'change' then change
          else add
          end
          nil
        end

        private

        # ---- change ----

        def change
          return SpaceOutdoorAir.change(@found, @entry[:set][:outdoor_air], @context) if @entry[:select][:what] == 'space'

          # a curve of set is one curve, which all of them have
          @context.sharing_curves do
            @found.each do |component|
              ComponentFactory.autosize(component) if @entry[:autosize]
              ComponentFactory.change(component, @entry[:set], @context)
            end
          end
        end

        # ---- remove ----

        def remove
          case @entry[:select][:what]
          when 'air_loop' then @found.each { |loop| remove_air_loop(loop) }
          when 'plant_loop' then remove_plant_loops(@found, only_unused: @entry[:only_unused])
          else @found.each { |component| remove_component(component) if live?(component) }
          end
        end

        def live?(object)
          @model.getObject(object.handle).is_initialized
        end

        def remove_air_loop(loop)
          dedicated = HVAC.air_loop_role(loop) == 'doas'
          zones = loop.thermalZones
          managers = loop.availabilityManagers.map(&:handle)
          outdoor_air = loop.airLoopHVACOutdoorAirSystem
          components = loop.supplyComponents.to_a
          components += outdoor_air.get.components.to_a if outdoor_air.is_initialized
          # a coil in a unit goes with the unit, though it is on a plant loop too
          components = components.reject { |component| SystemRoles.type(component) == 'Node' }.map(&:handle)
          @model.getAirLoopHVACDedicatedOutdoorAirSystems.each { |system| system.removeAirLoop(loop) if system.airLoops.any? { |served| served.handle == loop.handle } }
          @record[:removed] << loop.nameString
          loop.remove
          # OpenStudio leaves what is on a plant loop as well, and the night cycle manager
          components.each { |handle| remove_left(handle) }
          managers.each { |handle| remove_left(handle) { |manager| manager.sources.empty? } }
          zones.each { |zone| no_dedicated_outdoor_air(zone) } if dedicated
        end

        def remove_left(handle)
          object = @model.getObject(handle)
          return unless object.is_initialized

          object = object.get
          return if block_given? && !yield(object)

          remove_own_pumps(object)
          object.remove
        end

        # The pumps a heat pump has on its branch of the source loop (see condenser_inlet_components), which go with it:
        # alone on the branch, they would move water past the other heat pumps.
        def remove_own_pumps(object)
          heat_pump = [@model.getHeatPumpPlantLoopEIRHeating(object.handle), @model.getHeatPumpPlantLoopEIRCooling(object.handle)].find(&:is_initialized)&.get
          return if heat_pump.nil? || heat_pump.secondaryPlantLoop.empty?

          source_loop = heat_pump.secondaryPlantLoop.get
          branch = source_loop.demandComponents(source_loop.demandSplitter, heat_pump) + source_loop.demandComponents(heat_pump, source_loop.demandMixer)
          others = branch.reject { |component| SystemRoles.type(component).match?(/\A(?:Node|Connector)/) || component.handle == heat_pump.handle }
          pumps, rest = others.partition { |component| SystemRoles.type(component).match?(/\A(?:Pump|HeaderedPumps)/) }
          # with other equipment on the branch, the pumps still have a use
          return if pumps.empty? || rest.any? { |component| !SystemRoles.type(component).match?(/\A(?:Pipe|TemperingValve)/) }

          if rest.empty?
            @record[:removed].concat(pumps.map(&:nameString))
            pumps.each(&:remove)
          else
            @context.warn("#{pumps.map { |pump| "'#{pump.nameString}'" }.join(', ')} on the branch of '#{heat_pump.nameString}' of plant loop '#{source_loop.nameString}' " \
                          "stays there with #{rest.map { |component| "'#{component.nameString}'" }.join(', ')}, without the heat pump")
          end
        end

        # A zone whose dedicated outdoor air system is gone is sized for its own ventilation again.
        def no_dedicated_outdoor_air(zone)
          return if zone.airLoopHVACs.any? { |loop| HVAC.air_loop_role(loop) == 'doas' }

          checked(zone.sizingZone, stated: false).setAccountforDedicatedOutdoorAirSystem(false)
        end

        # Remove plant loops, each once nothing uses it: the chilled water loop, and then the condenser
        # water loop its chiller was on.
        def remove_plant_loops(loops, only_unused:)
          left = loops.to_a
          loop do
            unused = left.select { |plant_loop| RetrofitBuilder.loads(plant_loop).empty? }
            break if unused.empty?

            unused.each { |plant_loop| remove_plant_loop(plant_loop) }
            left -= unused
          end
          return if left.empty? || only_unused

          still = left.map { |plant_loop| "'#{plant_loop.nameString}' serves #{RetrofitBuilder.loads(plant_loop).map(&:nameString).sort.join(', ')}" }
          raise ArgumentError, "a plant loop in use cannot be removed: #{still.join('; ')}. Remove or replace what it serves in an earlier operation, " \
                               'or give only_unused: true to leave a loop in use as it is'
        end

        def remove_plant_loop(plant_loop)
          sources = RetrofitBuilder.sources(plant_loop).map(&:handle)
          managers = plant_loop.availabilityManagers.map(&:handle)
          @record[:removed] << plant_loop.nameString
          plant_loop.remove
          # a chiller or a heat exchanger stays on its other loop
          sources.each { |handle| remove_left(handle) }
          managers.each { |handle| remove_left(handle) { |manager| manager.sources.empty? } }
        end

        def remove_component(component)
          name = component.nameString
          unit = SystemRoles.container(component)
          if unit then empty_part(SystemRoles.concrete(unit), component)
          elsif terminal?(component)
            detach_terminal(*terminal_place(component))
          else
            remove_own_pumps(component)
            component.remove
          end
          raise ArgumentError, "OpenStudio does not remove '#{name}' from where it is" if live?(component)

          @record[:removed] << name
        end

        # Take a part out of the unit that holds it.
        def empty_part(unit, component)
          part = unit_part(unit, component)
          raise ArgumentError, "'#{unit.nameString}' has to have '#{component.nameString}': replace it, or the whole unit" unless unit.respond_to?("reset#{part}")

          unit.public_send("reset#{part}")
          component.remove
        end

        def unit_part(unit, component)
          UNIT_PARTS.each do |reader, part|
            next unless unit.respond_to?(reader)

            held = unit.public_send(reader)
            held = held.is_initialized ? held.get : nil if held.respond_to?(:is_initialized)
            return part if held && held.handle == component.handle
          end
          raise ArgumentError, "'#{component.nameString}' is a part of '#{unit.nameString}' (#{SystemRoles.type(unit)}) that cannot be exchanged"
        end

        # ---- replace ----

        def replace
          groups = @entry[:one_per] == 'loop' ? @found.group_by { |component| the_loop(component).handle.to_s }.values : @found.map { |component| [component] }
          suffixes = suffixes(groups.map(&:first))
          groups.each_with_index do |components, index|
            components = components.select { |component| live?(component) }
            next if components.empty?

            first = first_of(components)
            (components - [first]).each { |component| remove_component(component) if live?(component) }
            replace_component(first, new_specs(suffixes[index]))
          end
        end

        # Of the components of a loop that one takes the place of, the one it goes in the place of: the
        # first in the direction of flow.
        def first_of(components)
          return components.first if components.size == 1

          order = flow_order(the_loop(components.first))
          components.min_by { |component| order.index(component.handle.to_s) || order.size }
        end

        def flow_order(loop)
          loop.supplyComponents.map { |component| component.handle.to_s }
        end

        # The loop a component is on the supply side of, or for a coil and a unit the air loop.
        def the_loop(component)
          places = @context.selector.places(component)
          handle = (places[:air_loop] + places[:supply] + places[:demand]).first
          raise ArgumentError, "'#{component.nameString}' is on no loop, so one_per loop does not say what replaces it" if handle.nil?

          object = @model.getObject(OpenStudio.toUUID(handle)).get
          object.to_AirLoopHVAC.is_initialized ? object.to_AirLoopHVAC.get : object.to_PlantLoop.get
        end

        # What tells the copies of a spec object apart when several are built from it: the zone or the
        # loop each is for, or where two have that in common the component each replaces.
        def suffixes(targets)
          return [nil] if targets.size == 1

          places = targets.map do |target|
            next target.nameString unless target.to_HVACComponent.is_initialized || target.to_ZoneHVACComponent.is_initialized

            at = @context.selector.places(target)
            handle = (at[:zone] + at[:air_loop] + at[:supply] + at[:demand]).first
            object = handle && @model.getObject(OpenStudio.toUUID(handle))
            object&.is_initialized ? object.get.nameString : target.nameString
          end
          places.uniq.size == targets.size ? places : targets.map(&:nameString)
        end

        # The component specs of +with+, as a list, with the names of one copy of them.
        def new_specs(suffix)
          with = @entry[:with]
          list = with.is_a?(Array) ? with : [with]
          suffix.nil? ? list : list.map { |spec| spec.rewrap(ZoneGroups.named_copy(spec, suffix)) }
        end

        def replace_component(old, specs)
          name = old.nameString
          # The new one may have the old one's name, and has it when its spec gives none.
          old.setName("#{name} (replaced)")
          named = specs.each_with_index.map { |spec, index| own_name(spec, name, index) }
          added = place_new(old, named)
          raise ArgumentError, "OpenStudio does not remove '#{name}' from where it is" if live?(old)

          @record[:removed] << name
          @record[:added].concat(added.map(&:nameString))
        end

        def own_name(spec, name, index)
          return spec if spec[:name] || (spec[:air_terminal_type].nil? && spec[:obj_type].nil?)

          spec.rewrap(ZoneGroups.plain(spec).merge(name: index.zero? ? name : "#{name} #{index + 1}"))
        end

        # @return [Array<OpenStudio::Model::ModelObject>] the new components
        def place_new(old, specs)
          unit = SystemRoles.container(old)
          if @entry[:keep] && (unit || terminal?(old) || zone_equipment?(old))
            raise ArgumentError, "keep is for a unit on an air stream, and '#{old.nameString}' is #{unit ? "a part of '#{unit.nameString}'" : 'none'}"
          end

          if unit then [replace_part(SystemRoles.concrete(unit), old, single(specs, 'a unit has one of each part'))]
          elsif terminal?(old) then [replace_terminal(old, single(specs, 'a zone has one terminal of an air loop'))]
          elsif zone_equipment?(old) then replace_zone_equipment(old, specs)
          else replace_on_stream(old, specs)
          end
        end

        # OpenStudio has a unitary system for zone equipment, though it is on an air loop.
        def zone_equipment?(component)
          component.to_ZoneHVACComponent.is_initialized && @context.selector.places(component)[:air_loop].empty?
        end

        def single(specs, reason)
          raise ArgumentError, "with is a list of #{specs.size}, and #{reason}" if specs.size > 1

          specs.first
        end

        def replace_part(unit, old, spec)
          part = unit_part(unit, old)
          new = ComponentFactory.build(spec, @context)
          checked(unit, 'with').public_send("set#{part}", new)
          old.remove
          new
        end

        def terminal?(component)
          SystemRoles.type(component).start_with?('AirTerminal')
        end

        # @return [Array] the zone and the air loop of a terminal
        def terminal_place(terminal)
          zone = @model.getThermalZones.find { |candidate| candidate.equipment.any? { |equipment| equipment.handle == terminal.handle } }
          air_loop = zone && zone.airLoopHVACs.find { |loop| loop.demandComponents.any? { |component| component.handle == terminal.handle } }
          raise ArgumentError, "the terminal '#{terminal.nameString}' serves no zone of an air loop" if air_loop.nil?

          [zone, air_loop]
        end

        def detach_terminal(zone, air_loop)
          raise ArgumentError, "OpenStudio does not take zone '#{zone.nameString}' off air loop '#{air_loop.nameString}'" unless air_loop.removeBranchForZone(zone)
        end

        def replace_terminal(old, spec)
          raise ArgumentError, "a terminal is replaced by one with an air_terminal_type, not by obj_type '#{spec[:obj_type]}'" if spec[:air_terminal_type].nil?

          zone, air_loop = terminal_place(old)
          keep = rank(zone, old)
          detach_terminal(zone, air_loop)
          new = SpecError.at(spec) { ZoneBuilder.build_terminal(spec, @context) }
          Metadata.record(new, spec)
          checked(air_loop, 'with').addBranchForZone(zone, new)
          restore_rank(zone, new, keep)
          ZoneBuilder.apply_terminal_zone_control(zone, new, spec)
          new
        end

        def replace_zone_equipment(old, specs)
          zone = old.to_ZoneHVACComponent.get.thermalZone
          raise ArgumentError, "'#{old.nameString}' is in no zone" if zone.empty?

          zone = zone.get
          keep = rank(zone, old)
          old.remove
          specs.each_with_index.map do |spec, index|
            new = ZoneBuilder.add_zone_equipment(zone, [spec], @context).first.first
            restore_rank(zone, new, keep) if index.zero? && spec[:equipment_list_position].nil?
            new
          end
        end

        # The place of a unit in the order its zone's equipment runs in.
        def rank(zone, equipment)
          [zone.equipmentInCoolingOrder, zone.equipmentInHeatingOrder].map { |order| order.index { |object| object.handle == equipment.handle } }
        end

        def restore_rank(zone, equipment, rank)
          cooling, heating = rank
          checked(zone, stated: false).setCoolingPriority(equipment, cooling + 1) if cooling
          checked(zone, stated: false).setHeatingPriority(equipment, heating + 1) if heating
        end

        # Replace a component that stands by itself on an air stream or a plant loop. Of a list, the
        # first goes in the old one's place. On an air stream the others follow it, in airflow order;
        # on the supply side of a plant loop each gets a branch of its own beside it.
        def replace_on_stream(old, specs)
          on_air = !@context.selector.places(old)[:air_loop].empty?
          plant_loop = on_air ? nil : supply_loop(old)
          specs = specs.map { |spec| with_control_zone(spec, old) } if on_air
          components = specs.map { |spec| ComponentFactory.build(spec, @context) }
          keep_parts(old, components) if @entry[:keep]
          managers = OutletManagers.new(outlet_node(old))
          offered = plant_loop ? scheme_ranges(plant_loop, old) : []
          put(components.first, inlet_node(old), plant_loop)
          components.each_cons(2) do |upstream, downstream|
            plant_loop ? PlantLoopBuilder.place_branch(plant_loop, [downstream]) : checked(downstream, 'with').addToNode(outlet_node(upstream))
          end
          old_name = old.nameString
          remove_own_pumps(old)
          old.remove
          components.each { |component| check_place(component, old_name, plant_loop, on_air) }
          managers.restore(outlet_node(plant_loop ? components.first : components.last))
          offered.each { |scheme, limit| components.each { |component| offer(scheme, limit, component) } }
          components
        end

        # Move parts of a unit to the one that replaces it. They are not built anew, so they keep their
        # sizes, their curves, their schedules and their place on a plant loop.
        def keep_parts(old, components)
          new = SystemRoles.concrete(single(components, 'one unit takes the place of the one whose parts it keeps'))
          old_unit = SystemRoles.concrete(old)
          @entry[:keep].each do |name|
            reader = KEPT_PARTS.fetch(name)
            part = UNIT_PARTS.fetch(reader)
            label = name.tr('_', ' ')
            [old_unit, new].each { |unit| raise ArgumentError, "a #{SystemRoles.type(unit)} has no #{label} that can be moved" unless unit.respond_to?("reset#{part}") && unit.respond_to?("set#{part}") }
            held = old_unit.public_send(reader)
            raise ArgumentError, "'#{old.nameString}' has no #{label} to keep" if held.empty?
            raise ArgumentError, "'#{new.nameString}' keeps the old unit's #{label} and has one of its own in components: leave that out, or give it another role" if new.public_send(reader).is_initialized
            raise ArgumentError, "'#{new.nameString}' cannot keep the multispeed coil '#{held.get.nameString}' and have a multispeed_performance, which would not count its stages" if multispeed?(held.get) && new.designSpecificationMultispeedObject.is_initialized

            old_unit.public_send("reset#{part}")
            checked(new, 'keep').public_send("set#{part}", held.get)
          end
        end

        def multispeed?(component)
          SystemRoles.type(component).end_with?('MultiSpeed')
        end

        # OpenStudio can accept a component and still leave it off the loop.
        def check_place(component, old_name, plant_loop, on_air)
          placed = if plant_loop then plant_loop.supplyComponents.any? { |on_loop| on_loop.handle == component.handle }
                   elsif on_air then component.airLoopHVAC.is_initialized || component.airLoopHVACOutdoorAirSystem.is_initialized
                   else true
                   end
          raise ArgumentError, "OpenStudio does not connect '#{component.nameString}' in the place of '#{old_name}'" unless placed
        end

        def put(component, node, plant_loop)
          return if plant_loop && PlantLoopBuilder.already_on_plant_loop?(component) && component.plantLoop.get.handle == plant_loop.handle

          return PlantLoopBuilder.keeping_fluid(plant_loop) { checked(component, 'with').addToNode(node) } if plant_loop

          checked(component, 'with').addToNode(node)
        end

        def supply_loop(component)
          handle = @context.selector.places(component)[:supply].first
          handle && @model.getPlantLoop(OpenStudio.toUUID(handle)).get
        end

        # A unitary system is controlled from a zone. On an air loop that serves one, that is the one.
        def with_control_zone(spec, old)
          return spec unless spec[:obj_type].to_s.start_with?('AirLoopHVACUnitary') && spec[:control_zone_name].nil?

          zones = the_loop(old).thermalZones
          zones.size == 1 ? spec.rewrap(ZoneGroups.plain(spec).merge(control_zone_name: zones.first.nameString)) : spec
        end

        def inlet_node(component)
          SystemRoles.node_of(component, %i[airInletModelObject supplyInletModelObject primaryAirInletModelObject inletModelObject])
        end

        def outlet_node(component)
          SystemRoles.air_outlet_node(component)
        end

        # The operation schemes and ranges of a plant loop that offer a component. The loop never runs
        # what no range offers.
        def scheme_ranges(plant_loop, component)
          SCHEMES.flat_map do |reader|
            scheme = plant_loop.public_send(reader)
            scheme = scheme.is_initialized ? scheme.get.to_PlantEquipmentOperationRangeBasedScheme : nil
            next [] if scheme.nil? || scheme.empty?

            scheme = SystemRoles.concrete(scheme.get)
            scheme.loadRangeUpperLimits.select { |limit| scheme.equipment(limit).any? { |object| object.handle == component.handle } }.map { |limit| [scheme, limit] }
          end
        end

        def offer(scheme, limit, component)
          checked(scheme, stated: false).addEquipment(limit, component) unless scheme.equipment(limit).any? { |object| object.handle == component.handle }
        end

        # ---- add_to ----

        def add
          what = @entry[:select][:what]
          suffixes = suffixes(@found)
          plain = ZoneGroups.plain(@entry)
          placement = plain.slice(:before, :after)
          body = plain.slice(*ADD_KEYS[what]).reject { |key, _| placement.key?(key) }
          @found.each_with_index do |target, index|
            before = @model.handles.to_set(&:to_s)
            copy = suffixes[index].nil? ? body : ZoneGroups.named_copy(body, suffixes[index])
            send(:"add_to_#{what}", target, @entry.rewrap(copy.merge(placement)))
            @record[:added].concat(added_since(before))
          end
        end

        def added_since(before)
          @model.getModelObjects.select do |object|
            !before.include?(object.handle.to_s) && (object.to_HVACComponent.is_initialized || object.to_ZoneHVACComponent.is_initialized) &&
              !SystemRoles.type(object).match?(/\A(?:Node|Connector)/) && SystemRoles.container(object).nil?
          end.map(&:nameString).sort
        end

        def add_to_air_loop(air_loop, spec)
          if spec[:before] || spec[:after]
            add_beside(air_loop, spec)
          else
            AirLoopBuilder.place_supply_components(air_loop, spec[:supply_components] || [], @context, air_loop.isDualDuct)
            add_outdoor_air_components(air_loop, spec[:oa_components]) if spec[:oa_components]
          end
          AirLoopBuilder.place_supply_inlet_components(air_loop, spec[:supply_inlet_components] || [], @context)
          AirLoopBuilder.place_relief_components(air_loop, spec[:relief_components] || [], @context)
          AirLoopBuilder.place_return_components(air_loop, spec[:return_components] || [], @context)
        end

        def add_outdoor_air_components(air_loop, specs)
          outdoor_air = air_loop.airLoopHVACOutdoorAirSystem
          raise ArgumentError, "air loop '#{air_loop.nameString}' has no outdoor air system for oa_components" if outdoor_air.empty?

          AirLoopBuilder.place_oa_components(outdoor_air.get, specs, @context)
        end

        # Where on a loop {add_beside} puts components: which of the places of a component is the one
        # beside which they can go, and what that is called.
        BESIDE = { 'air_loop' => [:air_loop, 'by itself on an air stream'], 'plant_loop' => [:supply, 'on its supply side'] }.freeze

        # Add components next to one a loop has, in the direction of flow. On a plant loop they are on
        # the branch of that one, in series with it.
        #
        # @return [Array<OpenStudio::Model::ModelObject>] the components
        def add_beside(loop, spec)
          what = @entry[:select][:what]
          place, where = BESIDE.fetch(what)
          kind = what.tr('_', ' ')
          side = spec[:before] ? :before : :after
          fits = @context.selector.select(spec[side], what: 'component').select do |component|
            SystemRoles.container(component).nil? && live?(component) && @context.selector.places(component)[place].include?(loop.handle.to_s)
          end
          raise ArgumentError, "#{side} #{@context.selector.describe(spec[side])}: #{kind} '#{loop.nameString}' has no such component #{where}" if fits.empty?
          raise ArgumentError, "#{side} selects #{fits.size} components of #{kind} '#{loop.nameString}' (#{fits.map(&:nameString).join(', ')}) where one is meant" if fits.size > 1

          neighbor = fits.first
          node = outlet_node(neighbor) if side == :after
          new = nil
          added = []
          (spec[:supply_components] || spec[:oa_components]).each do |component_spec|
            if component_spec[:spm_type] && spec[:oa_components]
              AirLoopBuilder.place_oa_setpoint_manager(loop.airLoopHVACOutdoorAirSystem.get, new, component_spec, @context)
              next
            end
            new = ComponentFactory.build(component_spec, @context)
            checked(new, side).addToNode(side == :before ? inlet_node(neighbor) : node)
            node = outlet_node(new)
            added << new
          end
          added
        end

        # Whether EnergyPlus runs a component of a plant loop only when an operation scheme of the loop asks
        # for it. Pipes and pumps do without, and so does a heat exchanger that is uncontrolled or follows a
        # setpoint.
        def needs_scheme?(component)
          exchanger = component.to_HeatExchangerFluidToFluid
          return exchanger.get.controlType.start_with?('OperationScheme') if exchanger.is_initialized

          !SystemRoles.type(component).match?(/\A(?:Pipe|Pump|HeaderedPumps)/)
        end

        def add_to_plant_loop(plant_loop, spec)
          added = { supply_components: [] }
          PlantLoopBuilder.keeping_fluid(plant_loop) { added[:supply_components] = add_beside(plant_loop, spec) } if spec[:before] || spec[:after]
          build = ->(specs) { PlantLoopBuilder.build_all(specs, @context, steam_loop: plant_loop.fluidType == 'Steam') }
          PlantLoopBuilder.place_series_on_node(build.call(spec[:supply_inlet_components]), plant_loop.supplyInletNode)
          added[:supply_branches] = (spec[:supply_branches] || []).flat_map { |branch| build.call(branch).tap { |components| PlantLoopBuilder.place_branch(plant_loop, components) } }
          PlantLoopBuilder.place_series_on_node(build.call(spec[:supply_outlet_components]), plant_loop.supplyOutletNode)
          build.call(spec[:demand_components]).each { |component| checked(plant_loop, 'demand_components').addDemandBranchForComponent(component) }
          PlantLoopBuilder.place_series_on_node(build.call(spec[:demand_inlet_components]), plant_loop.demandInletNode)
          added = added.transform_values { |components| components.select { |component| needs_scheme?(component) } }.reject { |_, components| components.empty? }
          return if added.empty? || SCHEMES.none? { |reader| plant_loop.public_send(reader).is_initialized }

          @context.warn("plant loop '#{plant_loop.nameString}' has an operation scheme that lists its equipment, and #{added.map { |key, components| "#{components.map(&:nameString).join(', ')} (#{key})" }.join(' and ')} is not in it, so it never runs")
        end

        def add_to_zone(zone, spec)
          ZoneBuilder.build(spec.rewrap(ZoneGroups.plain(spec).merge(zone_name: zone.nameString)), @context)
        end
      end

      # The setpoint managers on the outlet node of a component that is replaced. The node goes with
      # the component unless it is the end of the loop, and its managers with the node.
      class OutletManagers
        # @param node [OpenStudio::Model::Node] the outlet node
        def initialize(node)
          @managers = node.setpointManagers.map { |manager| { handle: manager.handle, name: manager.nameString, copy: manager.clone(manager.model).to_SetpointManager.get } }
          @model = node.model
        end

        # @param node [OpenStudio::Model::Node] the outlet node of the new component
        # @return [void]
        def restore(node)
          @managers.each do |manager|
            if @model.getObject(manager[:handle]).is_initialized
              manager[:copy].remove
            else
              manager[:copy].addToNode(node)
              manager[:copy].setName(manager[:name])
            end
          end
          nil
        end
      end

      # What the EnergyManagementSystem objects of a model refer to, to find those whose object is gone.
      # EnergyPlus stops on a program that uses the sensor or the actuator of an object that is not there.
      class EmsReferences
        # @param model [OpenStudio::Model::Model] the model before the operations
        def initialize(model)
          @model = model
          @points = {}
          @programs = {}
          points = model.getEnergyManagementSystemActuators + model.getEnergyManagementSystemSensors + model.getEnergyManagementSystemInternalVariables
          return if points.empty?

          named = nil
          points.each do |point|
            target = if point.respond_to?(:actuatedComponent)
                       component = point.actuatedComponent
                       component.is_initialized ? component.get.handle : nil
                     else
                       key = point.respond_to?(:keyName) ? point.keyName : point.internalDataIndexKeyName
                       named ||= handles_by_name
                       key.start_with?('{') ? OpenStudio.toUUID(key) : named[key.downcase]
                     end
            # what lost its object before the retrofit is left as it is
            @points[point.handle] = { name: point.nameString, target: target, served: serves_equipment?(target) } unless target.nil? || !held?(target)
          end
          (model.getEnergyManagementSystemPrograms.to_a + model.getEnergyManagementSystemSubroutines.to_a).each do |program|
            # a program names a sensor or an actuator, or gives its handle
            words = program.body.scan(/\{\h{8}(?:-\h{4}){3}-\h{12}\}|[A-Za-z_]\w*/).to_set(&:downcase)
            @programs[program.handle] = @points.select { |handle, point| words.include?(point[:name].downcase) || words.include?(handle.to_s.downcase) }.keys
          end
        end

        # Remove the programs that only act on objects that are gone, and the sensors and actuators no
        # program is left for. Warn of a program that acts on others too, which needs its author.
        #
        # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
        # @return [void]
        def sweep(context)
          dead = @points.reject { |_handle, point| held?(point[:target]) }.keys
          return if dead.empty?

          # an actuator of a schedule that served what is gone has nothing left to control
          idle = @points.select { |handle, point| point[:served] && actuator?(handle) && !serves_equipment?(point[:target]) }.keys

          @programs.each do |handle, uses|
            gone = uses & dead
            next if gone.empty? || !held?(handle)

            if (uses.select { |use| actuator?(use) } - dead - idle).empty?
              remove_program(handle)
              dead |= (uses & idle).reject { |use| @programs.any? { |other, used| held?(other) && used.include?(use) } }
            else
              dead -= gone
              context.warn("EnergyManagementSystem program '#{@model.getObject(handle).get.nameString}' uses #{gone.map { |use| @points[use][:name] }.join(', ')}, of objects the retrofit removed, " \
                           'and acts on others that are left: EnergyPlus will not run it as it is')
            end
          end
          dead.each { |handle| @model.getObject(handle).get.remove if held?(handle) }
          nil
        end

        private

        def held?(handle)
          @model.getObject(handle).is_initialized
        end

        def actuator?(handle)
          @model.getEnergyManagementSystemActuator(handle).is_initialized
        end

        # Whether something other than an EMS object uses a schedule.
        def serves_equipment?(handle)
          schedule = @model.getSchedule(handle)
          schedule.is_initialized && schedule.get.sources.any? { |user| !user.iddObject.name.match?(/\AOS:(EnergyManagementSystem|AdditionalProperties|Schedule)/) }
        end

        def handles_by_name
          @model.getModelObjects.select { |object| object.to_HVACComponent.is_initialized || object.to_ZoneHVACComponent.is_initialized || object.to_Loop.is_initialized }
                .to_h { |object| [object.nameString.downcase, object.handle] }
        end

        def remove_program(handle)
          program = @model.getObject(handle).get
          managers = program.sources.filter_map { |source| source.to_EnergyManagementSystemProgramCallingManager }.select(&:is_initialized).map(&:get)
          program.remove
          managers.each { |manager| manager.remove if manager.programs.empty? }
        end
      end
    end
  end
end
