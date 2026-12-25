require 'set'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:Selector

    # The air loops, plant loops, zones or components of a model that a selector selects.
    #
    # @example The boilers of the hot water loops
    #   HVAC.select_hvac(model, what: 'component', role: 'boiler', of: { what: 'plant_loop', role: 'hot_water' })
    #
    # @example The packaged rooftop units of a zone group
    #   HVAC.select_hvac(model, what: 'air_loop', role: 'single_zone_packaged', serves: { zone_group: 'Retail' })
    #
    # @param model [OpenStudio::Model::Model] the model
    # @param selector [Hash] a selector (see {Selector}; string or symbol keys)
    # @return [Array<OpenStudio::Model::ModelObject>] what it selects, in name order; empty when nothing fits
    # @raise [ArgumentError] on a selector that is not valid
    def self.select_hvac(model, selector)
      Selector.new(model).select(ComponentFactory.deep_symbolize(selector))
    end

    # Selects what a retrofit changes: air loops, plant loops, zones, spaces and components, by what they are
    # rather than by what they are called.
    #
    #   { "what": "component", "role": "boiler", "of": { "what": "plant_loop", "role": "hot_water" } }
    #
    # +what+ says which kind of object is selected. The other keys narrow it, and an object is
    # selected when it fits all of them:
    #
    # - +name+: the name, or one of several
    # - +role+: the role, or one of several (see {SystemRoles})
    # - +type+: a component's class, or one of several, as obj_type and air_terminal_type give it
    # - +metadata+: names and values the object's own metadata has (see {Metadata}); a value is met by
    #   a list that holds it
    # - +serves+: an air loop that serves a zone of this zone selector
    # - +of+: a component of this air loop, plant loop or zone, given as a selector; a zone served by
    #   this air loop
    # - +side+: with a plant loop as +of+, the +supply+ or the +demand+ side
    # - +zone_group+, +stories+, +stories_exclude+: a zone, as elsewhere in a spec (see {ZoneGroups})
    # - +space_type+: a space of this space type, or one of several, by the name of the SpaceType or its
    #   standards space type. A space is +of+ a zone, or of an air loop that serves its zone
    #
    # A selector looks at the objects it was made with, so that everything a retrofit selects is
    # selected from the model as it was before the retrofit.
    class Selector
      # The keys each kind of object can be selected by.
      KEYS = {
        'air_loop' => %i[name role metadata serves],
        'plant_loop' => %i[name role metadata],
        'zone' => %i[name metadata of zone_group stories stories_exclude],
        'space' => %i[name space_type metadata of],
        'component' => %i[name role type metadata of side]
      }.freeze

      # The keys that say which objects a selector is after. A component selector needs one: what a
      # loop is made of includes its pipes and nodes.
      IDENTIFYING_KEYS = %i[name role type metadata].freeze

      # What each kind of object can be +of+.
      PARENTS = { 'component' => %w[air_loop plant_loop zone], 'zone' => %w[air_loop], 'space' => %w[air_loop zone] }.freeze

      # @param model [OpenStudio::Model::Model] the model
      def initialize(model)
        @model = model
        @held = model.handles.to_set(&:to_s)
      end

      # The errors of a selector, found without a model.
      #
      # @param selector [Object] a selector, with symbol keys
      # @param what [String, nil] the kind of object, for a selector whose place says it
      # @return [Array<String>]
      def self.problems(selector, what: nil)
        return ["a selector is an object, got #{selector.inspect}"] unless selector.is_a?(Hash)

        kind = what || selector[:what]
        return ["what #{kind.inspect} is not one of #{KEYS.keys.join(', ')}"] unless KEYS.key?(kind)
        return ["what '#{selector[:what]}' cannot be selected here, only #{what}"] if what && selector[:what] && selector[:what] != what

        errors = (selector.keys - KEYS[kind] - [:what]).map { |key| "#{kind} selector: '#{key}' is not one of its keys (#{KEYS[kind].join(', ')})" }
        roles = { 'air_loop' => SystemRoles::AIR_LOOP_ROLES, 'plant_loop' => SystemRoles::PLANT_LOOP_ROLES, 'component' => SystemRoles::COMPONENT_ROLES.keys }[kind]
        (Array(selector[:role]) - (roles || [])).each { |role| errors << "#{kind} selector: role '#{role}' is not one of #{roles.join(', ')}" } if roles
        unknown = Array(selector[:type]).reject { |type| OpenStudio::Model.const_defined?(type) || ZoneBuilder::SUPPORTED_TERMINALS.include?(type) } if kind == 'component'
        errors << "component selector: type #{unknown.map { |type| "'#{type}'" }.join(', ')} is not an OpenStudio class" unless unknown.nil? || unknown.empty?
        errors << 'zone selector: stories needs a zone_group' if kind == 'zone' && !selector.key?(:zone_group) && (selector.key?(:stories) || selector.key?(:stories_exclude))
        errors << "component selector: give one of #{IDENTIFYING_KEYS.join(', ')}" if kind == 'component' && (selector.keys & IDENTIFYING_KEYS).empty?
        errors << "metadata is an object of names and values, got #{selector[:metadata].inspect}" if selector.key?(:metadata) && !selector[:metadata].is_a?(Hash)
        errors + nested_problems(selector, kind)
      end

      # @return [Array<String>] the errors of the selectors in a selector
      def self.nested_problems(selector, kind)
        errors = []
        errors += problems(selector[:serves], what: 'zone').map { |problem| "serves: #{problem}" } if selector.key?(:serves)
        if selector.key?(:of)
          of = selector[:of]
          parent = of.is_a?(Hash) ? of[:what] : nil
          allowed = PARENTS.fetch(kind)
          errors += of.is_a?(Hash) && !allowed.include?(parent) ? ["of: what #{parent.inspect} is not one of #{allowed.join(', ')}"] : problems(of).map { |problem| "of: #{problem}" }
        end
        if selector.key?(:side)
          errors << "component selector: side '#{selector[:side]}' is not one of supply, demand" unless %w[supply demand].include?(selector[:side])
          errors << 'component selector: side needs an of that selects a plant_loop' unless selector[:of].is_a?(Hash) && selector[:of][:what] == 'plant_loop'
        end
        errors
      end
      private_class_method :nested_problems

      # What a selector selects.
      #
      # @param selector [Hash] a selector, with symbol keys
      # @param what [String, nil] the kind of object, for a selector whose place says it
      # @return [Array<OpenStudio::Model::ModelObject>] each as its own class, in name order
      # @raise [ArgumentError] on a selector that is not valid
      def select(selector, what: nil)
        errors = Selector.problems(selector, what: what)
        raise ArgumentError, errors.join('; ') unless errors.empty?

        case what || selector[:what]
        when 'air_loop' then air_loops(selector)
        when 'plant_loop' then plant_loops(selector)
        when 'zone' then zones(selector)
        when 'space' then spaces(selector)
        else components(selector)
        end.sort_by(&:nameString)
      end

      # The one loop a selector selects, where a key names one.
      #
      # @param selector [Hash] a selector
      # @param what [String] 'air_loop' or 'plant_loop'
      # @return [OpenStudio::Model::Loop] the loop
      # @raise [ArgumentError] when the selector selects none or several
      def one(selector, what)
        found = select(selector, what: what)
        return found.first if found.size == 1

        kind = what.tr('_', ' ')
        raise ArgumentError, "the selector #{describe(selector)} selects no #{kind}: #{candidates(what)}" if found.empty?

        raise ArgumentError, "the selector #{describe(selector)} selects #{found.size} #{kind}s (#{found.map(&:nameString).join(', ')}) where one is meant"
      end

      # A selector as text, for a message.
      #
      # @param selector [Hash] a selector
      # @return [String]
      def describe(selector)
        JSON.generate(Metadata.plain(selector))
      end

      # What there is to select, for a message about a selector that selects nothing.
      #
      # @param what [String] the kind of object
      # @return [String]
      def candidates(what)
        case what
        when 'air_loop' then listed('air loops', held(@model.getAirLoopHVACs)) { |loop| HVAC.air_loop_role(loop) }
        when 'plant_loop' then listed('plant loops', held(@model.getPlantLoops)) { |loop| HVAC.plant_loop_role(loop) || 'no role' }
        when 'zone' then "the model has #{held(@model.getThermalZones).size} zones"
        when 'space'
          types = held(@model.getSpaces).map { |space| space.spaceType }.select(&:is_initialized).map { |type| type.get.nameString }.uniq.sort
          "the space types of the model's #{held(@model.getSpaces).size} spaces are #{types.join(', ')}"
        else
          roles = SystemRoles::COMPONENT_ROLES.keys.select { |role| all_components.any? { |component| SystemRoles.component?(component, role) } }
          "the roles of the model's components are #{roles.join(', ')}"
        end
      end

      # The systems and zones a component is of. A coil in a unit is of what the unit is of, as well as
      # of the plant loop it is on itself.
      #
      # @param component [OpenStudio::Model::ModelObject] the component
      # @return [Hash{Symbol => Array<String>}] the handles of its +:air_loop+, +:zone+, and +:supply+
      #   and +:demand+ plant loops
      def places(component)
        index[component.handle.to_s]
      end

      private

      def held(objects)
        objects.select { |object| @held.include?(object.handle.to_s) }
      end

      def listed(title, objects)
        return "the model has no #{title}" if objects.empty?

        "the model's #{title} are #{objects.sort_by(&:nameString).map { |object| "#{object.nameString} (#{yield object})" }.join(', ')}"
      end

      def air_loops(selector)
        served = selector[:serves] && select(selector[:serves], what: 'zone').map(&:handle)
        held(@model.getAirLoopHVACs).select do |loop|
          fits?(loop, selector) { HVAC.air_loop_role(loop) } && (served.nil? || loop.thermalZones.any? { |zone| served.include?(zone.handle) })
        end
      end

      def plant_loops(selector)
        held(@model.getPlantLoops).select { |loop| fits?(loop, selector) { HVAC.plant_loop_role(loop) } }
      end

      def zones(selector)
        zones = selector[:zone_group] ? ZoneGroups.select(@model, selector).first : held(@model.getThermalZones)
        loops = selector[:of] && select(selector[:of]).map(&:handle)
        zones.select { |zone| fits?(zone, selector) && (loops.nil? || zone.airLoopHVACs.any? { |loop| loops.include?(loop.handle) }) }
      end

      def spaces(selector)
        zones = selector[:of] && select(selector[:of]).flat_map { |parent| selector[:of][:what] == 'zone' ? [parent] : parent.thermalZones.to_a }.to_set { |zone| zone.handle.to_s }
        types = selector[:space_type] && Array(selector[:space_type])
        held(@model.getSpaces).select do |space|
          next false unless fits?(space, selector)
          next false if types && (space_type_names(space) & types).empty?

          zones.nil? || (space.thermalZone.is_initialized && zones.include?(space.thermalZone.get.handle.to_s))
        end
      end

      # The names a space type goes by: its own, and that of the standards space type it is.
      def space_type_names(space)
        return [] if space.spaceType.empty?

        type = space.spaceType.get
        [type.nameString, type.standardsSpaceType.then { |name| name.is_initialized ? name.get : nil }].compact
      end

      def components(selector)
        parents = selector[:of] && select(selector[:of]).to_set { |parent| parent.handle.to_s }
        keys = parents && { 'air_loop' => [:air_loop], 'zone' => [:zone], 'plant_loop' => selector[:side] ? [selector[:side].to_sym] : %i[supply demand] }[selector[:of][:what]]
        roles = selector[:role] && Array(selector[:role])
        types = selector[:type] && Array(selector[:type])
        found = all_components.select do |component|
          next false if types && !types.include?(SystemRoles.type(component))
          next false if roles && roles.none? { |role| SystemRoles.component?(component, role) }

          fits?(component, selector) && (parents.nil? || keys.any? { |key| places(component)[key].any? { |place| parents.include?(place) } })
        end
        found.map { |component| SystemRoles.concrete(component) }
      end

      # Whether an object has the name, the metadata and, for a loop, the role a selector gives.
      def fits?(object, selector)
        return false if selector[:name] && !Array(selector[:name]).include?(object.nameString)
        return false if selector[:metadata] && !metadata?(object, selector[:metadata])
        return false if selector[:role] && block_given? && !Array(selector[:role]).include?(yield)

        true
      end

      def metadata?(object, wanted)
        own = Metadata.of(object)
        return false if own.nil?

        Metadata.plain(wanted).all? { |key, value| own[key] == value || (own[key].is_a?(Array) && own[key].include?(value)) }
      end

      # The components of the model, without what only connects them.
      def all_components
        @all_components ||= held(@model.getModelObjects).select do |object|
          (object.to_HVACComponent.is_initialized || object.to_ZoneHVACComponent.is_initialized) &&
            !SystemRoles.type(object).match?(/\A(?:Node|Connector|AirLoopHVACZone|ThermalZone|PortList|AirLoopHVACOutdoorAirSystem\z)/)
        end
      end

      def index
        @index ||= begin
          on = Hash.new { |places, handle| places[handle] = { air_loop: [], zone: [], supply: [], demand: [] } }
          held(@model.getAirLoopHVACs).each { |loop| index_air_loop(loop, on) }
          held(@model.getPlantLoops).each do |loop|
            { supply: loop.supplyComponents, demand: loop.demandComponents }.each do |side, components|
              components.each { |component| on[component.handle.to_s][side] << loop.handle.to_s }
            end
          end
          held(@model.getThermalZones).each { |zone| zone.equipment.each { |equipment| on[equipment.handle.to_s][:zone] << zone.handle.to_s } }
          add_parts(on)
          on
        end
      end

      def index_air_loop(loop, places)
        outdoor_air = loop.airLoopHVACOutdoorAirSystem
        components = loop.supplyComponents + loop.demandComponents
        components += outdoor_air.get.components if outdoor_air.is_initialized
        components.each { |component| places[component.handle.to_s][:air_loop] |= [loop.handle.to_s] }
        nil
      end

      # Give each part of a unit the places of the unit, which may itself be part of another.
      def add_parts(places)
        all_components.each do |component|
          own = places[component.handle.to_s]
          unit = SystemRoles.container(component)
          until unit.nil?
            places[unit.handle.to_s].each { |key, handles| own[key] |= handles }
            unit = SystemRoles.container(unit)
          end
        end
        nil
      end
    end
  end
end
