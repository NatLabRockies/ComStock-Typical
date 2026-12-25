module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:SpecComposer
    # Writes the HVAC creator spec of a typical system, to read, change and build.
    #
    # The methods that build a typical system (create_cbecs_hvac_system, the model_add_* methods)
    # decide a lot on the way: which plants a system needs, whether one is there already, which zones
    # get which equipment. So the spec is not written by a second set of rules beside them. They build
    # the system in a copy of the model, and every spec they hand to {HVAC.apply_hvac} on the way is
    # collected and joined into one.
    #
    # What such a method does without a spec would be missing from the result. The joined spec is
    # therefore built in another copy, strictly, and the two models are compared
    # ({ModelDifferences}). A spec that does not build the same system is refused, not returned.
    module SpecComposer
      # The sections a joined spec has, in the order apply_hvac builds them.
      SECTIONS = Validation::SECTION_ORDER

      # The schedule OpenStudio makes when it is first asked for.
      ALWAYS_ON = 'Always On Discrete'.freeze

      # The keys a composed entry leads with, so that it says first what it is.
      LEADING_KEYS = %i[name zone_group stories quantities].freeze

      # A spec and the models it was checked on.
      Composition = Struct.new(:spec, :rebuilt)

      # Collect a spec {HVAC.apply_hvac} has built, while a system is being composed.
      #
      # @param context [OpenstudioStandards::HVAC::BuildContext] the context it was built in
      # @param spec [Hash] the spec
      # @return [void]
      def self.note(context, spec)
        return if @collecting.nil? || @collecting[:model] != context.model

        @collecting[:specs] << renamed(ZoneGroups.plain(spec), context.system_renames)
        nil
      end

      # A spec with its systems under the names they got: a second '3 Zone VRF System' is numbered.
      def self.renamed(node, names)
        return node if names.empty?

        case node
        when Hash then node.transform_values { |value| renamed(value, names) }
        when Array then node.map { |element| renamed(element, names) }
        when String then names.fetch(node, node)
        else node
        end
      end
      private_class_method :renamed

      # Write the spec of what a block adds to a model.
      #
      # @param model [OpenStudio::Model::Model] the model, which is not changed
      # @param zone_groups [Boolean] write one entry for the zones of a zone group where they all get
      #   the same system
      # @yield [copy] adds the systems to the copy it is given
      # @return [Composition] the spec, and the copy it was built in as a check
      # @raise [ArgumentError] when the block adds something the spec cannot hold
      def self.compose(model, zone_groups: true, &block)
        built = model.clone(true).to_Model
        specs = collect(built, &block)
        spec = join(specs)
        raise ArgumentError, 'nothing was built, so there is no HVAC creator spec to write' if spec.empty?

        remove_replaced_schedules(model, built, strings(specs) - strings(spec))

        schedules = schedule_entries(model, built, spec)
        spec = { schedules: schedules }.merge(spec) unless schedules.empty?
        spec = zones_by_name(model, spec)

        grouped = zone_groups ? ZoneGroupWriter.new(model).write(spec) : spec
        if grouped != spec
          grouped = number_repeated_names(grouped)
          rebuilt, problems = rebuild(model, built, grouped)
          return Composition.new(grouped, rebuilt) if problems.empty?

          OpenStudio.logFree(OpenStudio::Warn, BuildContext::LOG_CHANNEL,
                             "The composed spec names its zones: written for zone groups it would not build the same system: #{problems.join('; ')}")
        end
        spec = number_repeated_names(spec)
        rebuilt, problems = rebuild(model, built, spec)
        return Composition.new(spec, rebuilt) if problems.empty?

        raise ArgumentError, "an HVAC creator spec cannot hold all of this system. Built from its spec, the model would have:\n  #{problems.join("\n  ")}"
      end

      # The values the spec of a typical system states, by the object they are on. Values a changed
      # spec has in common with them are the typical system's and not the author's (see
      # {StatedValues}).
      #
      # @param model [OpenStudio::Model::Model] the model, before the spec is built in it
      # @param spec [Hash] the spec, which has a starting_point
      # @return [Hash] what {StatedValues.by_identity} gives for the typical system
      # @raise [SpecError] when the starting point cannot be composed
      def self.starting_values(model, spec)
        spec = ZoneGroups.plain(spec)
        from = spec[:starting_point]
        zones = from[:zone_names] && BuildContext.new(model).zones(from[:zone_names])
        # A zone's objects are named one way in an entry for its group and another in one of its own, so
        # a spec that names a zone in a building with zone groups is compared with the system in both.
        forms = [true]
        forms << false if (spec[:zone_info] || []).any? { |entry| entry.key?(:zone_name) } && !ZoneGroups.groups(model).empty?
        forms.each_with_object({}) do |zone_groups, values|
          composition = compose(model, zone_groups: zone_groups) { |copy| add_system_type(copy, from[:hvac_system_type], from[:template], zones) }
          values.merge!(StatedValues.by_identity(composition.rebuilt))
        end
      rescue ArgumentError => e
        raise SpecError.new("starting_point: #{e.message}", 'starting_point')
      end

      # Add a system type to a model.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param hvac_system_type [String] a system type of create_cbecs_hvac_system
      # @param template [String] the standard template
      # @param zones [Array<OpenStudio::Model::ThermalZone>, nil] the zones one system type serves, or
      #   nil for the building, divided as create_typical_building_from_model divides it
      # @return [void]
      # @raise [ArgumentError] when the system type is not one, or was not built
      def self.add_system_type(model, hvac_system_type, template, zones)
        standard = Standard.build(template)
        raise ArgumentError, "template '#{template}' is not a standard" if standard.nil?

        added = if zones.nil?
                  CreateTypical.add_hvac_system_type(model, standard, hvac_system_type)
                else
                  own = zones.map { |zone| model.getThermalZone(zone.handle).get }
                  HVAC.create_cbecs_hvac_system(model, standard, hvac_system_type, own)
                end
        raise ArgumentError, "HVAC system type '#{hvac_system_type}' is not one create_cbecs_hvac_system builds" unless added

        nil
      end

      # The zones a composed spec is for, in the form its starting_point gives them: whole zone groups
      # by selector, the other zones by name.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param zones [Array<OpenStudio::Model::ThermalZone>] the zones
      # @param zone_groups [Boolean] whether to use selectors
      # @return [Array<String, Hash>]
      def self.zone_references(model, zones, zone_groups: true)
        names = zones.map(&:nameString)
        zone_groups ? ZoneGroupWriter.new(model).references(names) : names
      end

      # Run a block with the specs it builds collected.
      def self.collect(model)
        previous = @collecting
        @collecting = { model: model, specs: [] }
        yield model
        @collecting[:specs]
      ensure
        @collecting = previous
      end
      private_class_method :collect

      # Join specs built one after another into one. A section's entries keep their order, and each
      # section is built after the ones it may refer to.
      def self.join(specs)
        SECTIONS.each_with_object({}) do |section, joined|
          entries = specs.flat_map { |spec| spec[section] || [] }.map { |entry| compact(entry) }
          entries = with_changes(entries) if section == :plant_loop_info
          joined[section] = entries unless entries.empty?
        end
      end
      private_class_method :join

      # Plant loop entries with every change to a loop (+existing+) written into the entry that makes
      # it. A change to a loop the model has already stays an entry of its own.
      def self.with_changes(entries)
        entries.each_with_object([]) do |entry, kept|
          target = entry[:existing] ? find_loop(kept, entry[:name]) : nil
          target.nil? ? kept << entry : change_loop(target, entry)
        end
      end
      private_class_method :with_changes

      # The entry of a plant loop among others and their secondary loops.
      def self.find_loop(entries, name)
        entries.each do |entry|
          return entry if entry[:name] == name

          found = entry[:secondary_loop] && find_loop([entry[:secondary_loop]], name)
          return found if found
        end
        nil
      end
      private_class_method :find_loop

      def self.change_loop(entry, change)
        design = change.fetch(:design_info, {})
        # a temperature may be in F in one entry and in C in the other
        stems = design.keys.map { |key| key.to_s.sub(/_[fcrk]\z/, '') }
        kept = (entry[:design_info] || {}).reject { |key, _| stems.include?(key.to_s.sub(/_[fcrk]\z/, '')) }
        entry[:design_info] = kept.merge(design) unless design.empty?
        if change[:controls]
          nodes = change[:controls].map { |control| control[:spm_node] }
          entry[:controls] = (entry[:controls] || []).reject { |control| nodes.include?(control[:spm_node]) } + change[:controls]
        end
        entry.merge!(change.reject { |key, _| %i[name existing design_info controls].include?(key) })
        nil
      end
      private_class_method :change_loop

      # A copy without the keys that hold nothing, which a builder reads as left out.
      def self.compact(node)
        case node
        when Hash then node.each_with_object({}) { |(key, value), copy| copy[key] = compact(value) unless value.nil? }
        when Array then node.map { |element| compact(element) }
        else node
        end
      end
      private_class_method :compact

      # Build a spec in a copy of the model, as an authored spec is built, and compare the result with
      # the system it was composed from.
      #
      # @return [Array] the copy, and the differences
      def self.rebuild(model, built, spec)
        copy = model.clone(true).to_Model
        HVAC.apply_hvac(copy, spec, strict: true)
        [copy, ModelDifferences.between(built, copy)]
      end
      private_class_method :rebuild

      # Remove from the built model the setpoint schedules of a loop that was changed before the end,
      # which the joined spec does not name and nothing uses.
      def self.remove_replaced_schedules(model, built, names)
        names.uniq.each do |name|
          schedule = built.getScheduleRulesetByName(name)
          next if schedule.empty? || model.getScheduleByName(name).is_initialized || schedule.get.directUseCount.positive?

          schedule.get.remove
        end
        nil
      end
      private_class_method :remove_replaced_schedules

      # Entries for the schedules a system method made for the spec to name.
      #
      # @param model [OpenStudio::Model::Model] the model before
      # @param built [OpenStudio::Model::Model] the model with the system
      # @param spec [Hash] the joined spec
      # @return [Array<Hash>] schedules entries
      # @raise [ArgumentError] on a schedule that is not constant
      def self.schedule_entries(model, built, spec)
        named = strings(spec).uniq
        named.filter_map do |name|
          schedule = built.getScheduleByName(name)
          next if !schedule.is_initialized || model.getScheduleByName(name).is_initialized || name == ALWAYS_ON

          schedule_entry(schedule.get, model)
        end
      end
      private_class_method :schedule_entries

      def self.strings(node)
        case node
        when Hash then node.values.flat_map { |value| strings(value) }
        when Array then node.flat_map { |element| strings(element) }
        when String then [node]
        else []
        end
      end
      private_class_method :strings

      def self.schedule_entry(schedule, model)
        value, object = constant_value(schedule)
        raise ArgumentError, "the system uses schedule '#{schedule.nameString}', which is not constant: add it to the model before composing the spec" if value.nil?

        entry = { name: schedule.nameString }
        limits = schedule.scheduleTypeLimits
        kind = limits.is_initialized ? limits.get.nameString : nil
        if kind.to_s.casecmp?('Temperature')
          entry[:value_f] = OpenStudio.convert(value, 'C', 'F').get.round(6)
        else
          entry[:value] = value
        end
        # limits that are neither standard nor in the model are ones OpenStudio gives a schedule when it
        # is put to use, as for a humidity setpoint, and will give this one
        known = HVAC::STANDARD_TYPE_LIMITS.include?(kind.to_s.downcase) || (kind && model.getScheduleTypeLimitsByName(kind).is_initialized)
        entry[:type_limits] = kind if known
        entry[:constant_object] = true if object
        entry
      end
      private_class_method :schedule_entry

      # @return [Array] the value of a constant schedule and whether it is a Schedule:Constant; nil
      #   for a schedule that varies
      def self.constant_value(schedule)
        constant = schedule.to_ScheduleConstant
        return [constant.get.value, true] if constant.is_initialized

        ruleset = schedule.to_ScheduleRuleset
        return nil unless ruleset.is_initialized && ruleset.get.scheduleRules.empty?

        values = ruleset.get.defaultDaySchedule.values
        values.size == 1 ? [values.first, false] : nil
      end
      private_class_method :constant_value

      # Zones a system method gave by handle, as an EnergyManagementSystem sensor's key, by name: a
      # handle means nothing in another model.
      def self.zones_by_name(model, node)
        case node
        when Hash then node.transform_values { |value| zones_by_name(model, value) }
        when Array then node.map { |element| zones_by_name(model, element) }
        when /\A#{ModelDifferences::HANDLE}\z/
          zone = model.getThermalZone(OpenStudio.toUUID(node))
          zone.is_initialized ? zone.get.nameString : node
        else node
        end
      end
      private_class_method :zones_by_name

      # Give each component, setpoint manager and calling manager a name of its own. A system method
      # can give two the same and leave it to OpenStudio to number the second, which a strict build
      # refuses. The names in an entry for a zone group end with the zone's, so they only have to
      # differ from the others of the group.
      def self.number_repeated_names(spec)
        names = own_names(spec).to_h { |name| [name.downcase, false] }
        taken = Hash.new { |hash, zones| hash[zones] = names.dup }
        spec.transform_values { |entries| entries.map { |entry| number_names(entry, taken[entry.values_at(:zone_group, :stories)]) } }
      end
      private_class_method :number_repeated_names

      # @param taken [Hash{String=>Boolean}] the names of the spec, and whether each has been given
      def self.number_names(node, taken)
        case node
        when Hash
          copy = node.transform_values { |value| number_names(value, taken) }
          return copy unless named_object?(copy)

          name = copy[:name]
          if taken[name.downcase]
            number = 1
            number += 1 while taken.key?("#{name} #{number}".downcase)
            copy[:name] = "#{name} #{number}"
          end
          taken[copy[:name].downcase] = true
          copy
        when Array then node.map { |element| number_names(element, taken) }
        else node
        end
      end
      private_class_method :number_names

      def self.named_object?(node)
        node[:name].is_a?(String) && %i[obj_type spm_type calling_point].any? { |key| node.key?(key) }
      end
      private_class_method :named_object?

      def self.own_names(node)
        case node
        when Hash then (named_object?(node) ? [node[:name]] : []) + node.values.flat_map { |value| own_names(value) }
        when Array then node.flat_map { |element| own_names(element) }
        else []
        end
      end
      private_class_method :own_names

      # Rewrites a spec that names every zone as one written for zone groups.
      #
      # The entries of two zones say the same when they differ only in the zone's own name, in the
      # names of the objects made and where a key names the zone. Where every zone of a group has such
      # entries, or every zone of it on a story, one entry with zone_group takes their place. Any other
      # zone keeps its own.
      class ZoneGroupWriter
        # @param model [OpenStudio::Model::Model] the model, with its zones
        def initialize(model)
          # the zones of each selector: every zone group first, and then its zones on each story
          groups = ZoneGroups.groups(model)
          @members = groups.to_h { |group, zones| [{ zone_group: group }, zones.map(&:nameString)] }
          groups.each do |group, zones|
            stories = zones.group_by { |zone| ZoneGroups.stories(zone) }
            # a zone on two stories is in neither's entry alone
            next if stories.size < 2 || stories.keys.any? { |names| names.size != 1 }

            stories.each { |names, on_story| @members[{ zone_group: group, stories: names }] = on_story.map(&:nameString) }
          end
        end

        # @param spec [Hash] a spec that names its zones
        # @return [Hash] the spec written for zone groups, as far as its zones allow
        def write(spec)
          return spec if @members.empty? || spec[:zone_info].nil?

          spec = with_zone_lists(spec)
          served = spec[:zone_info].group_by { |entry| entry[:zone_name] }
          own_loops = loops_of_one_zone(spec)
          written = served.to_h { |zone, entries| [zone, without_zone(zone, entries, own_loops[zone] || [])] }
          chosen = groups_of(written.compact)
          return spec if chosen.empty?

          assemble(spec, written, chosen, own_loops)
        end

        # @param names [Array<String>] zone names
        # @return [Array<String, Hash>] a selector for each whole zone group among them, then the
        #   names left
        def references(names)
          chosen = choose { |zones| (zones - names).empty? }
          chosen.keys + (names - chosen.values.flatten)
        end

        private

        # The selectors whose zones the block accepts, without any that selects a zone of one before.
        def choose
          @members.each_with_object({}) do |(selector, zones), chosen|
            chosen[selector] = zones if (zones & chosen.values.flatten).empty? && yield(zones)
          end
        end

        # The spec with zone groups in place of zone names in its lists of zones.
        def with_zone_lists(node)
          case node
          when Hash
            node.to_h do |key, value|
              names = ZoneGroups::ZONE_LIST_KEYS.include?(key) && value.is_a?(Array) && value.all?(String)
              [key, names ? references(value) : with_zone_lists(value)]
            end
          when Array then node.map { |element| with_zone_lists(element) }
          else node
          end
        end

        # The air systems that serve one zone and are named for it, by the zone.
        def loops_of_one_zone(spec)
          zones = spec[:zone_info].group_by { |entry| entry[:air_loop_name] }.transform_values { |entries| entries.map { |entry| entry[:zone_name] }.uniq }
          (spec[:air_system_info] || []).each_with_object({}) do |entry, own|
            zone, *others = zones[entry[:name]]
            (own[zone] ||= []) << entry if zone && others.empty? && entry[:name].match?(whole_name(zone))
          end
        end

        # A zone's entries with its name taken out.
        #
        # @return [Hash, nil] :air and :zone entries, or nil when the zone's name is somewhere a zone
        #   group entry cannot put it back
        def without_zone(zone, zone_entries, air_entries)
          loops = air_entries.map { |entry| entry[:name] }
          catch(:named) do
            { air: air_entries.map { |entry| take_out(entry, zone, ZoneGroups::AIR_OWN_NAME_KEYS + ZoneGroups::AIR_FOLLOW_KEYS) },
              zone: zone_entries.map do |entry|
                body = entry.reject { |key, _| %i[zone_name air_loop_name].include?(key) }
                loop = entry[:air_loop_name]
                loop = shorten(loop, zone) if loops.include?(loop)
                (loop ? { air_loop_name: loop } : {}).merge(take_out(body, zone, ZoneGroups::OWN_NAME_KEYS))
              end }
          end
        end

        def take_out(node, zone, name_keys)
          case node
          when Hash
            node.to_h do |key, value|
              taken = if ZoneGroups::SINGLE_ZONE_KEYS.include?(key) && value == zone then :own_zone
                      elsif name_keys.include?(key) && value.is_a?(String) then shorten(value, zone)
                      else take_out(value, zone, name_keys)
                      end
              [key, taken]
            end
          when Array then node.map { |element| take_out(element, zone, name_keys) }
          when String
            throw(:named, nil) if node.match?(whole_name(zone))
            node
          when Float then node.round(9)
          else node
          end
        end

        # A name without the zone's: 'Core_ZN PTAC Fan' and 'PTAC Fan - Core_ZN' are both 'PTAC Fan'.
        def shorten(name, zone)
          short = name.gsub(whole_name(zone), ' ').gsub(/\s+/, ' ').gsub(/\A[\s-]+|[\s-]+\z/, '').gsub(/ - (?:- )+/, ' - ')
          throw(:named, nil) if short.empty?
          short
        end

        # The zone's name, not as a part of a longer one ('Zone 1' in 'Zone 10').
        def whole_name(zone)
          /(?<!\w)#{Regexp.escape(zone)}(?!\w)/
        end

        # The selectors whose zones all have the same entries.
        def groups_of(written)
          choose { |zones| zones.all? { |zone| written.key?(zone) } && zones.map { |zone| written[zone] }.uniq.size == 1 }
        end

        def assemble(spec, written, chosen, own_loops)
          group_of = chosen.flat_map { |group, zones| zones.map { |zone| [zone, group] } }.to_h
          loop_zone = own_loops.flat_map { |zone, entries| entries.map { |entry| [entry[:name], zone] } }.to_h
          names = group_loop_names(written, chosen)
          spec.to_h do |section, entries|
            next [section, entries] unless %i[air_system_info zone_info].include?(section)

            done = []
            [section, entries.flat_map do |entry|
              group = group_of[section == :zone_info ? entry[:zone_name] : loop_zone[entry[:name]]]
              next [entry] if group.nil?
              next [] if done.include?(group)

              done << group
              written[chosen[group].first][section == :zone_info ? :zone : :air].map { |body| group_entry(body, group, names, section) }
            end]
          end
        end

        # The name of each group's air systems. Two groups with the same one get the group's name in it.
        #
        # @return [Hash{Array=>String}] [group, name] => name
        def group_loop_names(written, chosen)
          pairs = chosen.flat_map { |group, zones| written[zones.first][:air].map { |entry| [group, entry[:name]] } }
          repeated = pairs.map(&:last).tally.select { |_name, count| count > 1 }
          pairs.to_h { |group, name| [[group, name], repeated.key?(name) ? [group[:zone_group], *group[:stories], name].join(' ') : name] }
        end

        def group_entry(body, group, names, section)
          entry = own_zone_selectors(body, group)
          key = section == :zone_info ? :air_loop_name : :name
          entry[key] = names.fetch([group, entry[key]], entry[key]) if entry.key?(key)
          # each zone's equipment is as the system type made it, not a share of a total
          entry = group.merge(quantities: 'per_zone').merge(entry)
          LEADING_KEYS.select { |lead| entry.key?(lead) }.to_h { |lead| [lead, entry[lead]] }.merge(entry)
        end

        def own_zone_selectors(node, group)
          case node
          when Hash then node.transform_values { |value| value == :own_zone ? group : own_zone_selectors(value, group) }
          when Array then node.map { |element| own_zone_selectors(element, group) }
          else node
          end
        end
      end
      private_constant :ZoneGroupWriter
    end

    # The HVAC creator spec of a typical system type: what create_cbecs_hvac_system would build, as a
    # document to read and change before it is built.
    #
    # The spec builds the system the system type builds, which is checked before it is returned. Where
    # the zones of a zone group all get the same system, it has one entry for the group.
    #
    # The values in it are the typical system's, not known facts about a building. Its starting_point
    # says so: {apply_hvac} then counts as stated only what differs from the typical system, and with
    # its apply_standard_sizing_and_controls 'fill' a standard replaces the typical values, as it does
    # those of a system type, and keeps the ones changed.
    #
    # @example A chiller and gas boiler VAV system with a boiler that is known
    #   spec = OpenstudioStandards::HVAC.compose_hvac_spec(model, 'VAV chiller with gas boiler reheat', template: '90.1-2013')
    #   boiler = spec[:plant_loop_info].flat_map { |loop| loop[:supply_branches].flatten }.find { |part| part[:obj_type] == 'BoilerHotWater' }
    #   boiler[:eff] = 0.78
    #   OpenstudioStandards::HVAC.apply_hvac(model, spec, strict: true)
    #
    # @param model [OpenStudio::Model::Model] the model, with its zones and thermostats. It is not
    #   changed
    # @param hvac_system_type [String] a system type of create_cbecs_hvac_system
    # @param template [String] the standard template, e.g. '90.1-2013'
    # @param zones [Array<OpenStudio::Model::ThermalZone>, nil] the zones to serve. By default the
    #   whole building, with systems divided as create_typical_building_from_model divides them: by
    #   occupancy type and by story
    # @param zone_groups [Boolean] write for zone groups where possible. False names every zone
    # @return [Hash] the spec, with symbol keys
    # @raise [ArgumentError] when the system type is unknown, or has parts a spec cannot hold
    def self.compose_hvac_spec(model, hvac_system_type, template:, zones: nil, zone_groups: true)
      composition = SpecComposer.compose(model, zone_groups: zone_groups) do |copy|
        SpecComposer.add_system_type(copy, hvac_system_type, template, zones)
      end
      starting_point = { hvac_system_type: hvac_system_type, template: template }
      starting_point[:zone_names] = SpecComposer.zone_references(model, zones, zone_groups: zone_groups) unless zones.nil?
      { custom_system_type: hvac_system_type, apply_standard_sizing_and_controls: 'fill', starting_point: starting_point }.merge(composition.spec)
    end

    # The HVAC creator spec of whatever a block adds to a model with the model_add_* methods, for a
    # system that is not one of the system types {compose_hvac_spec} takes.
    #
    # Its values count as stated, since there is no typical system to compare them with.
    #
    # @example
    #   spec = OpenstudioStandards::HVAC.capture_hvac_spec(model) do |copy|
    #     hot_water = OpenstudioStandards::HVAC.model_add_hw_loop(copy, 'NaturalGas')
    #     OpenstudioStandards::HVAC.model_add_baseboard(copy, copy.getThermalZones, hot_water_loop: hot_water)
    #   end
    #
    # @param model [OpenStudio::Model::Model] the model, with its zones. It is not changed
    # @param zone_groups [Boolean] write for zone groups where possible. False names every zone
    # @yield [copy] a copy of the model to add the systems to. Take zones and schedules from it
    # @return [Hash] the spec, with symbol keys
    # @raise [ArgumentError] when the block adds something a spec cannot hold
    def self.capture_hvac_spec(model, zone_groups: true, &block)
      SpecComposer.compose(model, zone_groups: zone_groups, &block).spec
    end
  end
end
