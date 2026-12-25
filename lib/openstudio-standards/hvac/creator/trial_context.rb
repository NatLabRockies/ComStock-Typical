module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:TrialContext
    # The build context of a trial build ({HVAC.check_hvac_spec}), which collects every error instead
    # of stopping at the first.
    #
    # Where a build raises, a trial build records the error with its spec path and goes on with the
    # next entry. An entry stops at its first error, so its components are then each built alone, to
    # find the errors of the others too. What a strict build refuses (a warning, a name that is taken,
    # a key no builder reads) is an error in a strict trial and a warning in one that is not.
    class TrialContext < BuildContext
      # @return [Array<String>] the errors, each with the spec path it is at
      attr_reader :errors

      # @return [Array<String>] the warnings
      attr_reader :warnings

      # @param model [OpenStudio::Model::Model] the model to build in: a copy, which is thrown away
      # @param strict [Boolean] whether the trial is of a strict build
      # @param allow_name_reuse [Boolean] whether it is of one that may reuse the name of a system
      def initialize(model, strict: true, allow_name_reuse: false)
        super
        @errors = []
        @warnings = []
        @error_paths = []
        @failed_paths = []
        @alone = false
      end

      # Build one entry, recording an error rather than raising it.
      #
      # @param entry [OpenstudioStandards::HVAC::SpecHash] the spec entry
      # @yield builds it
      # @return [Object, nil] the block's value, or nil when the entry failed
      def attempt(entry)
        yield
      rescue StandardError => e
        record(e, entry.path)
        @failed_paths << entry.path
        check_components(entry)
        nil
      end

      # Record a problem a strict build refuses, with the spec path it is at.
      #
      # @param message [String] the problem
      # @return [void]
      def refuse(message)
        path = SpecError.current_path
        located = path.nil? ? message : "#{path}: #{message}"
        list = @strict ? @errors : @warnings
        list << located unless list.include?(located)
        nil
      end

      # @param message [String] the warning message
      # @return [void]
      def warn(message)
        refuse(message)
      end

      # (see BuildContext#name_object)
      def name_object(object, name, key = 'name', system: false)
        # a component built alone has a namesake in the system it was first built in
        return super unless @alone

        object.setName(name.to_s)
        object
      end

      # Whether an entry that failed holds a spec path. What the builders read of such an entry says
      # nothing, since they stopped before the end of it.
      #
      # @param path [String] a spec path
      # @return [Boolean]
      def failed?(path)
        @failed_paths.any? { |failed| path == failed || path.start_with?("#{failed}.", "#{failed}[") }
      end

      private

      # The caller of a trial build is given the messages, so they are not logged as well.
      def log(level, message)
        @messages << { level: level, message: message }
        nil
      end

      # @param error [StandardError] the error
      # @param path [String] the path of the entry it came from, for an error that names none
      # @return [void]
      def record(error, path)
        at = error.is_a?(SpecError) ? error.path : path
        return if @error_paths.include?(at)

        @error_paths << at
        message = error.is_a?(ArgumentError) ? error.message : "#{error.message.lines.first.to_s.strip} (#{error.class})"
        @errors << (error.is_a?(SpecError) ? message : "#{at}: #{message}")
        nil
      end

      # Build each component of an entry that failed on its own, recording the error of each that
      # fails. For an entry built once per zone of a zone group, the components are those of the first
      # zone's copy.
      #
      # @param entry [OpenstudioStandards::HVAC::SpecHash] the entry
      # @return [void]
      def check_components(entry)
        check_node(first_copy(entry), SteamLoopBuilder.steam?(entry))
        nil
      end

      # @return [OpenstudioStandards::HVAC::SpecHash, nil] nil when the zone group selects nothing
      def first_copy(entry)
        return entry if entry.peek(:zone_group).nil?

        copies = entry.path.start_with?('air_system_info') ? ZoneGroups.expand_air_system(entry, @model).values : ZoneGroups.expand(entry, @model)
        copies.empty? ? nil : entry.rewrap(copies.first)
      rescue ArgumentError
        nil
      end

      # Check the components at and below a node of the spec, innermost first. One whose own parts
      # fail is not built: it would fail for the same reason.
      #
      # @return [Boolean] whether every one of them builds
      def check_node(node, steam)
        case node
        when Array then node.map { |element| check_node(element, steam) }.all?
        when SpecHash
          parts = node.keys.reject { |key| key == Metadata::KEY }.map { |key| check_node(node.peek(key), steam) }
          parts.all? && builds_alone?(node, steam)
        else true
        end
      end

      # @return [Boolean] whether the object a node states builds, disconnected; true for a node that
      #   states none
      def builds_alone?(node, steam)
        return true if %i[obj_type spm_type air_terminal_type].none? { |key| node.peek(key) }
        return false if @error_paths.include?(node.path)

        before = @model.handles
        @alone = true
        SpecError.at(node) do
          if node.peek(:obj_type) then ComponentFactory.build(node, self, steam_loop: steam)
          elsif node.peek(:spm_type) then SetpointManagerFactory.build(node, self)
          else ZoneBuilder.build_terminal(node, self)
          end
        end
        true
      rescue StandardError => e
        record(e, node.path)
        false
      ensure
        @alone = false
        BuildCleanup.remove_added(@model, before) unless before.nil?
      end
    end
  end
end
