module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ZoneGroups
    # Zone group selectors: a spec written against the zone groups of a building, not its zone names.
    #
    # The geometry that zones a building names its zones itself and tags each with the zone group
    # it belongs to, as the +zone_group+ additional property. A spec written before the geometry
    # exists cannot know the zone names, and one written for a group of zones would repeat itself
    # per zone. A selector names the group instead:
    #
    #   { "zone_group": "Office", "stories": ["Story B1"] }
    #
    # It selects the zones that carry the group, optionally only those on (+stories+) or not on
    # (+stories_exclude+) the named building stories. A zone is on a story when one of its spaces is.
    #
    # A +zone_info+ entry that carries a selector in place of +zone_name+ is built once per selected
    # zone ({expand}): the names of the objects it makes get the zone name appended, and its
    # absolute quantities are split between the zones by floor area. The other keys that name a
    # zone take a selector too: where one zone is meant it must select one ({one}), and in a list of
    # zones it stands for every zone it selects.
    module ZoneGroups
      # The thermal zone additional property that holds a zone's group.
      PROPERTY = 'zone_group'.freeze

      # The keys of a zone_info entry that select its zones and say how its quantities are stated.
      # They belong to the entry, not to the per-zone copies made from it.
      ENTRY_KEYS = %i[zone_group stories stories_exclude quantities].freeze

      # What the absolute quantities of a zone group entry are the total of.
      QUANTITIES = %w[group_total selection_total per_zone].freeze

      # Keys that name one zone, as a zone name or a selector that selects one zone.
      SINGLE_ZONE_KEYS = %i[control_zone_name master_zone_name return_plenum supply_plenum mixing_source].freeze

      # Of those, the keys of a zone's own air path. A selector there that selects several zones
      # means the one on the story of the zone being built: its plenum, its transfer air source.
      SAME_STORY_KEYS = %i[return_plenum supply_plenum mixing_source].freeze

      # Keys that hold a list of zones, as zone names and selectors.
      ZONE_LIST_KEYS = %i[zone_names].freeze

      # Keys of a zone_info entry whose value is the name of an object the entry makes (unit_name
      # names one back, within the entry). Each per-zone copy needs its own: OpenStudio numbers a
      # name that is taken, and the object then carries a name its spec does not give.
      OWN_NAME_KEYS = %i[name coil_name heating_coil_name cooling_coil_name controller_name unit_name].freeze

      # Keys of an air_system_info entry whose value is the name of an object the entry makes.
      AIR_OWN_NAME_KEYS = (OWN_NAME_KEYS + %i[controller_mv_name]).freeze

      # Keys of an air_system_info entry that name a component, which may be one the entry makes:
      # the value follows that component's name, and is kept when it names anything else.
      AIR_FOLLOW_KEYS = %i[spm_node reference_node].freeze

      # Unit suffixes of an absolute quantity: an air or water flow, a capacity or a power. A key
      # with one is split between the zones of a group, unless it is a rate per something
      # (w_per_cfm, flow_per_area_m3s), which is the same in every zone.
      SPLIT_SUFFIXES = %w[_cfm _m3s _gpm _btuh _w _bhp].freeze

      # Absolute quantities whose key carries no such suffix: a coil's UA and a storage capacity.
      SPLIT_KEYS = %w[ua_ip ua_si capacity_gj].freeze

      # Whether a key holds an absolute quantity, which a zone group entry states for the group and
      # each zone gets a share of. Every other number is kept as written: temperatures, pressures,
      # efficiencies, fractions and rates per flow or area describe each zone's equipment as well as
      # the group's, and counts and lengths (num_beams, circuit_length) cannot be split sensibly, so
      # an entry that needs them gives the value of one zone.
      #
      # @param key [String, Symbol] a spec key
      # @return [Boolean] whether its value is split between the zones of a group
      def self.split_key?(key)
        key = key.to_s
        SPLIT_KEYS.include?(key) || (key.end_with?(*SPLIT_SUFFIXES) && !key.include?('_per_'))
      end

      # The thermal zones of a model by the zone group they carry, each group in zone name order.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @return [Hash{String => Array<OpenStudio::Model::ThermalZone>}] zone group => its zones
      def self.groups(model)
        groups = Hash.new { |hash, group| hash[group] = [] }
        model.getThermalZones.sort_by { |zone| zone.name.get }.each do |zone|
          group = zone.additionalProperties.getFeatureAsString(PROPERTY)
          groups[group.get] << zone if group.is_initialized
        end
        groups
      end

      # The names of the building stories a zone is on: those of its spaces.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone
      # @return [Array<String>] the story names
      def self.stories(zone)
        zone.spaces.filter_map { |space| space.buildingStory.is_initialized ? space.buildingStory.get.name.get : nil }.uniq
      end

      # The zones a selector selects.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param selector [Hash] a selector: zone_group, and optionally stories and stories_exclude
      # @return [Array<Array<OpenStudio::Model::ThermalZone>>] the zones selected, and all the zones
      #   of the group, both in zone name order
      # @raise [ArgumentError] when no zone carries the group, a story is not in the model, or the
      #   story filters leave no zone
      def self.select(model, selector)
        group = selector[:zone_group].to_s
        groups = groups(model)
        unless groups.key?(group)
          known = if groups.empty?
                    "no thermal zone of the model carries one (it is the '#{PROPERTY}' additional property the building's zone groups write)"
                  else
                    "the model's zone groups are #{groups.keys.sort.join(', ')}"
                  end
          raise ArgumentError, "no thermal zone carries the zone_group '#{group}': #{known}"
        end

        only = selector[:stories]&.map(&:to_s)
        skip = (selector[:stories_exclude] || []).map(&:to_s)
        story_names = model.getBuildingStorys.map { |story| story.name.get }.sort
        unknown = ((only || []) + skip) - story_names
        unless unknown.empty?
          raise ArgumentError, "zone_group '#{group}': the model has no building story named #{unknown.map { |name| "'#{name}'" }.join(' or ')}; " \
                               "its stories are #{story_names.join(', ')}"
        end

        members = groups[group]
        selected = members.select do |zone|
          on = stories(zone)
          (only.nil? || !(on & only).empty?) && (on & skip).empty?
        end
        if selected.empty?
          raise ArgumentError, "zone_group '#{group}' has #{members.size} zones and the story filter leaves none " \
                               "(stories #{only.inspect}, stories_exclude #{skip.inspect})"
        end

        [selected, members]
      end

      # The one zone a selector selects, where a key names one zone. When the selector selects
      # several and +near+ is given, the one on a story of +near+ is meant.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param selector [Hash] a selector
      # @param near [OpenStudio::Model::ThermalZone, nil] the zone being built, for the keys of its
      #   air path
      # @return [OpenStudio::Model::ThermalZone] the zone
      # @raise [ArgumentError] when the selector does not come down to one zone
      def self.one(model, selector, near: nil)
        selected, = select(model, selector)
        if selected.size > 1 && near
          here = stories(near)
          same_story = selected.select { |zone| !(stories(zone) & here).empty? }
          selected = same_story unless same_story.empty?
        end
        return selected.first if selected.size == 1

        where = near ? " on the story of zone '#{near.name}'" : ''
        raise ArgumentError, "zone_group '#{selector[:zone_group]}' selects #{selected.size} zones#{where} " \
                             "(#{selected.map { |zone| zone.name.get }.join(', ')}) where one zone is meant; narrow it with stories"
      end

      # The share of an absolute quantity each selected zone gets.
      #
      # A share is the zone's floor area over the floor area the quantity is the total of: the whole
      # group's (group_total) or the selected zones' (selection_total). A zone with a multiplier
      # stands for that many zones, so its floor area counts that many times in the total, and its
      # share is that of one of them: EnergyPlus multiplies the zone's equipment with the zone. A
      # group with no floor area is shared equally.
      #
      # @param selected [Array<OpenStudio::Model::ThermalZone>] the zones an entry selects
      # @param members [Array<OpenStudio::Model::ThermalZone>] all the zones of the group
      # @param quantities [String] one of {QUANTITIES}
      # @return [Array<Float, nil>] the share of each selected zone; nil for per_zone, which splits nothing
      def self.shares(selected, members, quantities)
        return selected.map { nil } if quantities == 'per_zone'

        basis = quantities == 'selection_total' ? selected : members
        area = basis.sum { |zone| zone.floorArea * zone.multiplier }
        count = basis.sum(&:multiplier)
        selected.map { |zone| area.positive? ? zone.floorArea / area : 1.0 / count }
      end

      # The per-zone entries a zone group entry stands for: one plain zone_info entry for each zone
      # it selects, in zone name order, with zone_name set, the names of its objects made the
      # zone's own and its absolute quantities split (see {split_key?} and {shares}).
      #
      # @param entry [Hash] a zone_info entry with zone_group (symbol keys)
      # @param model [OpenStudio::Model::Model] the model
      # @return [Array<Hash>] the per-zone entries, as plain hashes with symbol keys
      # @raise [ArgumentError] when the entry also names a zone, or its selector or quantities are
      #   not valid
      def self.expand(entry, model)
        if entry[:zone_name]
          raise ArgumentError, "the entry gives zone_name '#{entry[:zone_name]}' and zone_group '#{entry[:zone_group]}'; " \
                               'an entry names one zone or selects a zone group'
        end

        quantities = (entry[:quantities] || 'group_total').to_s
        raise ArgumentError, "quantities '#{quantities}' is not one of #{QUANTITIES.join(', ')}" unless QUANTITIES.include?(quantities)

        selected, members = select(model, entry)
        body = plain(entry).reject { |key, _| ENTRY_KEYS.include?(key) }
        selected.zip(shares(selected, members, quantities)).map do |zone, share|
          { zone_name: zone.name.get }.merge(zone_copy(body, zone.name.get, share))
        end
      end

      # The per-zone entries an air_system_info entry with zone_group stands for: one plain air
      # system entry for each zone it selects, in zone name order, for that zone alone.
      #
      # A copy has the names of its objects made the zone's own (its name first: '<name> - <zone
      # name>'), its absolute quantities split as a zone entry's are, and the zone's name wherever a
      # key that names one zone (control_zone_name) gives a selector that selects the zone: of the
      # zones of the group, a zone's system is controlled from its own.
      #
      # @param entry [Hash] an air_system_info entry with zone_group (symbol keys)
      # @param model [OpenStudio::Model::Model] the model
      # @return [Hash{String => Hash}] zone name => the zone's entry, as a plain hash with symbol keys
      # @raise [ArgumentError] when the entry is one for an existing loop, or its selector or
      #   quantities are not valid
      def self.expand_air_system(entry, model)
        if entry[:existing]
          raise ArgumentError, "air system '#{entry[:name]}' gives existing and zone_group '#{entry[:zone_group]}': an existing air loop is found by its name, one loop to an entry"
        end

        quantities = (entry[:quantities] || 'group_total').to_s
        raise ArgumentError, "quantities '#{quantities}' is not one of #{QUANTITIES.join(', ')}" unless QUANTITIES.include?(quantities)

        selected, members = select(model, entry)
        body = plain(entry).reject { |key, _| ENTRY_KEYS.include?(key) }
        made = own_names(body, AIR_OWN_NAME_KEYS)
        selected.zip(shares(selected, members, quantities)).to_h do |zone, share|
          copy = zone_copy(body, zone.name.get, share, own_keys: AIR_OWN_NAME_KEYS, follow_keys: AIR_FOLLOW_KEYS, made: made)
          [zone.name.get, own_zone(model, copy, zone)]
        end
      end

      # Count the zone selectors of an air system entry built per zone as read: {expand_air_system}
      # has resolved each to the zone of the system it is in, so no builder is handed it.
      #
      # @param node [Object] the entry as apply_hvac wrapped it, or a part of it
      # @return [void]
      def self.read_zone_selectors(node)
        case node
        when Hash
          node.each_key do |key|
            next if key == Metadata::KEY

            # looked at without counting the key as read: that is the builders' to do
            value = node.is_a?(SpecHash) ? node.peek(key) : node[key]
            if SINGLE_ZONE_KEYS.include?(key) && value.is_a?(Hash)
              value.each { |_name, _part| nil }
            else
              read_zone_selectors(value)
            end
          end
        when Array then node.each { |element| read_zone_selectors(element) }
        end
        nil
      end

      # The names an entry gives the objects it makes.
      #
      # @param node [Object] the entry body, or a part of it
      # @param own_keys [Array<Symbol>] the keys that hold such a name
      # @return [Array<String>] the names
      def self.own_names(node, own_keys)
        case node
        when Hash
          node.flat_map do |key, value|
            next [] if key == Metadata::KEY

            own_keys.include?(key) && value.is_a?(String) ? [value] : own_names(value, own_keys)
          end
        when Array then node.flat_map { |element| own_names(element, own_keys) }
        else []
        end
      end
      private_class_method :own_names

      # A zone's air system entry with the zone's name wherever a key that names one zone gives a
      # selector that selects it.
      #
      # @param node [Object] the entry, or a part of it
      # @param zone [OpenStudio::Model::ThermalZone] the zone the system is built for
      # @return [Object] the node, with the zone's name for such selectors
      def self.own_zone(model, node, zone)
        case node
        when Hash
          node.to_h do |key, value|
            own = SINGLE_ZONE_KEYS.include?(key) && value.is_a?(Hash) && select(model, value).first.any? { |selected| selected.handle == zone.handle }
            [key, if key == Metadata::KEY then value
                  elsif own then zone.name.get
                  else own_zone(model, value, zone)
                  end]
          end
        when Array then node.map { |element| own_zone(model, element, zone) }
        else node
        end
      end
      private_class_method :own_zone

      # A spec with every selector replaced by the zones it selects: each zone group entry of
      # zone_info and of air_system_info by its per-zone entries, every other selector by a zone name
      # or names. A zone entry that names an air system built per zone names its own zone's. This is
      # the spec {HVAC.apply_hvac} builds from one that has selectors; it holds zone names only.
      #
      # @param model [OpenStudio::Model::Model] the model, with its zones
      # @param spec [Hash] a creator spec (string or symbol keys)
      # @return [Hash] the resolved spec, as plain hashes with symbol keys
      # @raise [ArgumentError] naming the zone_info entry, on a selector that cannot be resolved
      def self.resolve(model, spec)
        spec = plain(spec)
        # air system name => the zones it is built for, for the entries built per zone
        per_zone = Array(spec[:air_system_info]).select { |entry| entry.is_a?(Hash) && entry.key?(:zone_group) }.to_h do |entry|
          [entry[:name].to_s, select(model, entry).first.map { |zone| zone.name.get }]
        end
        spec.to_h do |section, value|
          if section == :zone_info && value.is_a?(Array)
            [section, value.each_with_index.flat_map { |entry, index| resolve_entry(model, entry, "zone_info[#{index}]", per_zone) }]
          elsif section == :air_system_info && value.is_a?(Array)
            [section, value.each_with_index.flat_map { |entry, index| resolve_air_system(model, entry, "air_system_info[#{index}]") }]
          elsif section == :fault_info && value.is_a?(Array)
            [section, value.flat_map { |entry| fault_entries(model, entry) }]
          else
            [section, resolve_references(model, value, nil)]
          end
        end
      end

      # The sections whose entries may carry +zone_group+ themselves, standing for the zones of the
      # group (see {expand}, {expand_air_system} and {fault_entries}).
      ENTRY_SECTIONS = %i[zone_info air_system_info fault_info].freeze

      # Every zone group selector a spec holds, and where, found without a model: the +zone_group+
      # of an entry of {ENTRY_SECTIONS}, a selector given for a key that names one zone
      # ({SINGLE_ZONE_KEYS}), and a selector in a list of zones ({ZONE_LIST_KEYS}). They are the
      # places {resolve} resolves. A tool that knows the zone groups a building will have (the
      # building spec that zones it) can check every selector before the geometry is built.
      #
      # @param spec [Hash] a spec conforming to the HVAC creator schema (string or symbol keys)
      # @return [Array<Hash>] in spec order, each { path:, zone_group:, stories:, stories_exclude: }
      #   with the spec path of the selector (e.g. "zone_info[2]", "air_system_info[0].control_zone_name")
      def self.selectors(spec)
        spec = plain(spec)
        found = []
        ENTRY_SECTIONS.each do |section|
          Array(spec[section]).each_with_index do |entry, index|
            found << selector_record("#{section}[#{index}]", entry) if entry.is_a?(Hash) && entry.key?(:zone_group)
          end
        end
        collect_selectors(spec, '', found)
        found
      end

      # @return [Hash] one entry of {selectors}
      def self.selector_record(path, selector)
        {
          path: path,
          zone_group: selector[:zone_group].to_s,
          stories: Array(selector[:stories]).map(&:to_s),
          stories_exclude: Array(selector[:stories_exclude]).map(&:to_s)
        }
      end
      private_class_method :selector_record

      # Add the selectors given for zone-naming keys under +node+ to +found+ (see {selectors}).
      def self.collect_selectors(node, path, found)
        case node
        when Hash
          node.each do |key, value|
            next if key == Metadata::KEY

            child = path.empty? ? key.to_s : "#{path}.#{key}"
            if SINGLE_ZONE_KEYS.include?(key) && value.is_a?(Hash)
              found << selector_record(child, value)
            elsif ZONE_LIST_KEYS.include?(key) && value.is_a?(Array)
              value.each_with_index { |item, index| found << selector_record("#{child}[#{index}]", item) if item.is_a?(Hash) }
            else
              collect_selectors(value, child, found)
            end
          end
        when Array
          node.each_with_index { |element, index| collect_selectors(element, "#{path}[#{index}]", found) }
        end
        nil
      end
      private_class_method :collect_selectors

      # The per-zone entries of a fault_info entry on the thermostats or humidistats of a zone group:
      # one for each zone, named for it as {FaultBuilder} names the fault it records there.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param entry [Hash] a fault_info entry
      # @return [Array<Hash>] the entry, or its per-zone entries
      def self.fault_entries(model, entry)
        return [entry] unless entry.is_a?(Hash) && entry.key?(:zone_group)

        zones = select(model, { zone_group: entry[:zone_group] }).first
        zones.map do |zone|
          copy = entry.reject { |key, _| key == :zone_group }.merge(zone_name: zone.name.get)
          copy[:name] = "#{entry[:name]} #{zone.name.get}" if entry[:name] && zones.size > 1
          copy
        end
      end

      # A deep copy of a spec object as plain hashes with symbol keys. Copying a {SpecHash} does not
      # count as reading its keys.
      #
      # @param node [Object] a hash, array, or scalar
      # @return [Object] the copy
      def self.plain(node)
        case node
        when Hash then node.keys.to_h { |key| [key.to_sym, plain(node.is_a?(SpecHash) ? node.peek(key) : node[key])] }
        when Array then node.map { |element| plain(element) }
        else node
        end
      end

      # One zone's copy of the body of a zone group entry.
      #
      # @param node [Object] the entry body, or a part of it
      # @param zone_name [String] the zone's name, appended to the names of the objects made
      # @param share [Float, nil] the zone's share of the absolute quantities; nil leaves them
      # @param own_keys [Array<Symbol>] the keys whose value is the name of an object the entry makes
      # @param follow_keys [Array<Symbol>] the keys whose value follows such a name when it is one
      # @param made [Array<String>] the names the entry gives the objects it makes
      # @return [Object] the copy
      def self.zone_copy(node, zone_name, share, own_keys: OWN_NAME_KEYS, follow_keys: [], made: [])
        case node
        when Hash
          node.to_h do |key, value|
            copied = if key == Metadata::KEY || (Validation::REFERENCE_KEYS.key?(key) && value.is_a?(Hash)) then value
                     elsif own_keys.include?(key) && value.is_a?(String) then "#{value} - #{zone_name}"
                     elsif follow_keys.include?(key) && made.include?(value) then "#{value} - #{zone_name}"
                     elsif share && value.is_a?(Numeric) && split_key?(key) then value * share
                     else zone_copy(value, zone_name, share, own_keys: own_keys, follow_keys: follow_keys, made: made)
                     end
            [key, copied]
          end
        when Array then node.map { |element| zone_copy(element, zone_name, share, own_keys: own_keys, follow_keys: follow_keys, made: made) }
        else node
        end
      end
      private_class_method :zone_copy

      # A copy of a spec object for one of several things it is built for, with the names of the objects
      # it makes made that one's own: '<name> - <suffix>'. Its quantities stay as they are.
      #
      # @param node [Object] the spec object, or a list of them
      # @param suffix [String] what the copy is for
      # @return [Object] the copy, as plain hashes with symbol keys
      def self.named_copy(node, suffix)
        body = plain(node)
        zone_copy(body, suffix, nil, own_keys: AIR_OWN_NAME_KEYS, follow_keys: AIR_FOLLOW_KEYS, made: own_names(body, AIR_OWN_NAME_KEYS))
      end

      # @param per_zone [Hash{String => Array<String>}] air system name => the zones it is built for
      # @return [Array<Hash>] the resolved per-zone entries of one zone_info entry
      def self.resolve_entry(model, entry, path, per_zone = {})
        return [entry] unless entry.is_a?(Hash)

        copies = entry.key?(:zone_group) ? expand(entry, model) : [entry]
        copies.map do |copy|
          near = model.getThermalZoneByName(copy[:zone_name].to_s)
          zones = per_zone[copy[:air_loop_name].to_s]
          unless zones.nil?
            unless zones.include?(copy[:zone_name].to_s)
              raise ArgumentError, "air system '#{copy[:air_loop_name]}' is built once for each zone of a zone group " \
                                   "(#{zones.map { |zone| "'#{zone}'" }.join(', ')}): zone '#{copy[:zone_name]}' is not one of them"
            end
            copy = copy.merge(air_loop_name: "#{copy[:air_loop_name]} - #{copy[:zone_name]}")
          end
          resolve_references(model, copy, near.is_initialized ? near.get : nil)
        end
      rescue ArgumentError => e
        raise SpecError.new("#{path}: #{e.message}", path)
      end
      private_class_method :resolve_entry

      # @return [Array<Hash>] the resolved per-zone entries of one air_system_info entry
      def self.resolve_air_system(model, entry, path)
        return [resolve_references(model, entry, nil)] unless entry.is_a?(Hash) && entry.key?(:zone_group)

        expand_air_system(entry, model).values.map { |copy| resolve_references(model, copy, nil) }
      rescue ArgumentError => e
        raise SpecError.new("#{path}: #{e.message}", path)
      end
      private_class_method :resolve_air_system

      # Replace the selectors under the keys that name zones by zone names.
      #
      # @param near [OpenStudio::Model::ThermalZone, nil] the zone of the entry being resolved
      # @return [Object] the node, with zone names for selectors
      def self.resolve_references(model, node, near)
        case node
        when Hash
          node.to_h do |key, value|
            resolved = if key == Metadata::KEY then value
                       elsif SINGLE_ZONE_KEYS.include?(key) && value.is_a?(Hash)
                         one(model, value, near: SAME_STORY_KEYS.include?(key) ? near : nil).name.get
                       elsif ZONE_LIST_KEYS.include?(key) && value.is_a?(Array)
                         value.flat_map { |item| item.is_a?(Hash) ? select(model, item).first.map { |zone| zone.name.get } : [item] }
                       else
                         resolve_references(model, value, near)
                       end
            [key, resolved]
          end
        when Array then node.map { |element| resolve_references(model, element, near) }
        else node
        end
      end
      private_class_method :resolve_references
    end
  end
end
