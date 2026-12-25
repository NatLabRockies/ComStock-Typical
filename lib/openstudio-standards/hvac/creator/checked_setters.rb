module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:CheckedSetters
    # Makes a value or connection OpenStudio refuses fail the build instead of being dropped.
    #
    # Most OpenStudio setters validate their argument (a numeric bound, a choice field's options, a
    # schedule's type limits) and return false when they refuse it, leaving the field unchanged. The
    # calls that connect objects (addToNode, addDemandBranchForComponent) do the same. A builder that
    # ignores the return value builds a model that silently differs from its spec. Every setter and
    # connection call in the creator therefore goes through {#checked}, which raises naming the
    # object, the call, and the value; test_checked_setters.rb fails on any such call that does not.
    #
    #   checked(boiler).setNominalThermalEfficiency(spec[:eff])
    #   checked(controller, 'economizer.max_enth').public_send(setter, value)
    #   checked(zone, 'air_path.return_plenum', hint: 'the zone must be on an air loop').setReturnPlenum(plenum)
    #
    # Only an explicit false is a refusal: void calls return nil, and setName returns the name it
    # applied, so both pass through. An argument of the wrong type, which OpenStudio raises on with
    # no mention of the object, is reported the same way.
    module CheckedSetters
      # The calls a {CheckedSetter} forwards: setters, connection calls, and their dynamic forms.
      CHECKED_CALL = /\A(?:(?:set|add|multiAdd)[A-Z]\w*|public_send|send)\z/.freeze

      # Wrap an object so the next setter or connection call on it raises if OpenStudio refuses it.
      #
      # @param object [OpenStudio::Model::ModelObject] the object to call
      # @param key [String, Symbol, nil] the spec key the value came from, named in the error
      # @param hint [String, nil] what usually causes a refusal here, appended to the error
      # @param stated [Boolean] whether the value is one the spec states, rather than a default for one
      #   it leaves out: a standard applied later replaces a default only (see {StatedValues})
      # @return [CheckedSetter] a one-call proxy for +object+
      def checked(object, key = nil, hint: nil, stated: true)
        CheckedSetter.new(object, key, hint, stated)
      end
      module_function :checked

      # Raise for a call OpenStudio refused.
      #
      # @param object [OpenStudio::Model::ModelObject] the object the call was made on
      # @param call [Symbol, String] the setter or connection method
      # @param args [Array] the arguments it was given
      # @param key [String, Symbol, nil] the spec key the value came from
      # @param hint [String, nil] the caller's hint, or OpenStudio's own message for a raised error
      # @return [void]
      # @raise [ArgumentError] always
      def self.rejected(object, call, args, key, hint = nil)
        shown = args.map { |arg| describe(arg) }.join(', ')
        from = key.nil? ? '' : " (spec key '#{key}')"
        hints = [hint, schedule_hint(args)].compact
        detail = hints.empty? ? '' : "; #{hints.join('; ')}"
        raise ArgumentError, "OpenStudio rejected #{shown} for #{describe(object)} #{call}#{from}#{detail}"
      end

      # A short description of a call's argument or receiver for an error message.
      #
      # @param value [Object] a model object or a plain value
      # @return [String] the class and name of a model object, otherwise the value's inspect
      def self.describe(value)
        return value.inspect unless value.is_a?(OpenStudio::Model::ModelObject)

        name = value.name
        name = name.is_initialized ? name.get : nil if name.respond_to?(:is_initialized)
        type = value.class.name.split('::').last
        name.nil? || name.empty? ? type : "#{type} '#{name}'"
      end

      # The usual cause of a refused schedule: type limits the field does not accept.
      #
      # @param args [Array] the refused call's arguments
      # @return [String, nil] the hint, or nil when no argument is a schedule
      def self.schedule_hint(args)
        schedule = args.find { |arg| arg.is_a?(OpenStudio::Model::Schedule) }
        return nil if schedule.nil?

        limits = schedule.scheduleTypeLimits
        has = limits.is_initialized ? "has '#{limits.get.name}' (#{limits.get.unitType})" : 'has none'
        "check the schedule type limits: the schedule #{has}, and a fraction field needs Fractional limits or none"
      end
    end

    # The proxy {CheckedSetters#checked} returns: it forwards one setter or connection call to the
    # wrapped object and raises when OpenStudio refuses it.
    class CheckedSetter < BasicObject
      # @param object [OpenStudio::Model::ModelObject] the wrapped object
      # @param key [String, Symbol, nil] the spec key the value came from
      # @param hint [String, nil] what usually causes a refusal here
      # @param stated [Boolean] whether the value is one the spec states
      def initialize(object, key, hint, stated)
        @object = object
        @key = key
        @hint = hint
        @stated = stated
      end

      # Forward a setter or connection call to the wrapped object, raising if it is refused.
      #
      # @return [Object] what the wrapped call returned
      # @raise [NoMethodError] for any other method, whose false result would not be a refusal
      # @raise [ArgumentError] when the call returns false or OpenStudio rejects an argument's type
      def method_missing(name, *args, &block)
        unless ::OpenstudioStandards::HVAC::CheckedSetters::CHECKED_CALL.match?(name)
          ::Kernel.raise ::NoMethodError, "checked(...) wraps a set or add call, not '#{name}'"
        end

        # A dynamic call (checked(obj).public_send(setter, value)) names the method in its arguments.
        call, *values = %i[public_send send].include?(name) ? args : [name, *args]
        begin
          result = @object.__send__(name, *args, &block)
        rescue ::TypeError, ::ArgumentError => e
          ::OpenstudioStandards::HVAC::CheckedSetters.rejected(@object, call, values, @key, e.message.lines.first.to_s.strip)
        end
        unless false.equal?(result)
          ::OpenstudioStandards::HVAC::StatedValues.note(@object, call, values, stated: @stated)
          return result
        end

        ::OpenstudioStandards::HVAC::CheckedSetters.rejected(@object, call, values, @key, @hint)
      end

      # @return [Boolean] whether the wrapped object responds to +name+
      def respond_to_missing?(name, include_private = false)
        @object.respond_to?(name, include_private)
      end
    end
  end
end
