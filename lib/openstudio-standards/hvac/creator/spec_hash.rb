require 'set'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:SpecAudit
    # Finds the spec keys no builder read, which therefore have no effect on the model.
    #
    # The schema can declare a key the builders never look at, a builder can read a key under one
    # option and not another, and of two keys for the same setting only the first may be consulted.
    # Each builds a model that silently differs from its spec. {apply_hvac} therefore wraps the spec
    # in {SpecHash}es, which record every key the builders read, and afterwards lists the keys
    # nothing read: a strict build raises on them, any build exposes them as
    # {BuildContext#unread_keys}.
    #
    # A key that is read counts as used, whatever the builder then does with the value; a value
    # OpenStudio refuses is caught separately by {CheckedSetters}.
    class SpecAudit
      # Top-level keys addressed to the caller rather than to the builders.
      NOT_BUILT = %w[apply_standard_sizing_and_controls starting_point].freeze

      def initialize
        @reads = Set.new
        @recording = false
      end

      # Record reads for the duration of the block. Reads outside it (structural validation, the
      # schema check) inspect the spec without applying it, so they are not counted.
      #
      # @return [Object] the block's value
      def recording
        previous = @recording
        @recording = true
        yield
      ensure
        @recording = previous
      end

      # Note that a builder read the key at +path+.
      #
      # @param path [String] the key's spec path
      # @return [void]
      def read(path)
        @reads << path if @recording
        nil
      end

      # The spec paths no builder read. A whole object nothing read is listed once, by its own path,
      # as is a key holding an object or list: what is inside something unread is not listed too.
      # Keys set to null are skipped.
      #
      # @param spec [SpecHash] the wrapped spec
      # @return [Array<String>] the unread paths, in spec order
      def unread(spec)
        collect_unread(spec, []) - NOT_BUILT
      end

      private

      def collect_unread(node, unread)
        case node
        when SpecHash
          present = node.keys.reject { |key| node.peek(key).nil? }
          paths = present.to_h { |key| [key, node.path_to(key)] }
          if !node.path.empty? && !present.empty? && present.none? { |key| @reads.include?(paths[key]) }
            unread << node.path
          else
            present.each { |key| @reads.include?(paths[key]) ? collect_unread(node.peek(key), unread) : unread << paths[key] }
          end
        when Array
          node.each { |element| collect_unread(element, unread) }
        end
        unread
      end
    end

    # A spec error that names the spec path of the object being built when it was raised.
    class SpecError < ArgumentError
      # @return [String] the spec path, e.g. 'plant_loop_info[0].supply_branches[1][0]'
      attr_reader :path

      # @param message [String] the error message, already prefixed with the path
      # @param path [String] the spec path
      def initialize(message, path)
        super(message)
        @path = path
      end

      # Build one spec object, prefixing an error raised while doing so with the object's spec path.
      # An error an inner object already located keeps that deeper path; a spec that is a plain
      # Hash (a builder called directly, outside apply_hvac) has no path and raises unchanged.
      #
      # @param spec [Hash] the spec object being built
      # @return [Object] the block's value
      # @raise [SpecError] in place of an ArgumentError, when +spec+ knows its path
      def self.at(spec)
        path = spec.respond_to?(:path) ? spec.path : ''
        enclosing = @current_path
        @current_path = path unless path.empty?
        yield
      rescue SpecError
        raise
      rescue ArgumentError => e
        raise if path.empty?

        raise new("#{path}: #{e.message}", path)
      ensure
        @current_path = enclosing
      end

      # The spec path of the object being built, inside the innermost {at}.
      #
      # @return [String, nil] nil when nothing with a path is being built
      def self.current_path
        @current_path
      end
    end

    # A spec object that knows where it sits in the spec and tells the {SpecAudit} which of its keys
    # are read. It is a Hash to every builder: +spec[:key]+, +fetch+, +dig+, +key?+, and iterating
    # its pairs or values all work as before and count as reads; listing its keys does not.
    #
    # +merge+ and +dup+ keep the class and the path, so a builder's adjusted copy still reports its
    # reads. The other copying methods (+select+, +slice+, +transform_values+) return a plain Hash:
    # keys read only through one would be reported unread, which errs on the visible side.
    class SpecHash < Hash
      # @return [String] this object's path in the spec, e.g. 'plant_loop_info[0].design_info'
      attr_reader :path

      # Wrap a parsed spec: every nested object becomes a SpecHash with symbol keys.
      #
      # @param object [Object] a hash, array, or scalar (string or symbol keys)
      # @param audit [SpecAudit] the audit that collects the reads
      # @param path [String] the object's path in the spec
      # @return [Object] the same structure, with every hash wrapped
      def self.wrap(object, audit, path = '')
        case object
        when SpecHash then object
        when Hash
          object.each_with_object(new(audit, path)) do |(key, value), wrapped|
            wrapped.store(key.to_sym, wrap(value, audit, wrapped.path_to(key)))
          end
        when Array then object.each_with_index.map { |element, index| wrap(element, audit, "#{path}[#{index}]") }
        else object
        end
      end

      # @param audit [SpecAudit] the audit that collects the reads
      # @param path [String] this object's path in the spec
      def initialize(audit, path)
        super()
        @audit = audit
        @path = path
      end

      # @param key [Symbol, String] a key of this object
      # @return [String] the key's spec path
      def path_to(key)
        @path.empty? ? key.to_s : "#{@path}.#{key}"
      end

      # Wrap an object a builder derived from this one (a zone group entry's copy for one zone) at
      # this object's path, so that a key the builders read in the copy counts as read here.
      #
      # @param derived [Hash] the derived spec object
      # @return [SpecHash] the derived object, wrapped
      def rewrap(derived)
        SpecHash.wrap(derived, @audit, @path)
      end

      # Read a key without counting it as a read.
      alias peek []

      # @return [Object, nil] the value, counted as a read
      def [](key)
        @audit.read(path_to(key))
        super
      end

      # @return [Object] the value, counted as a read
      def fetch(key, *default, &block)
        @audit.read(path_to(key))
        super
      end

      # @return [Boolean] whether the key is present, counted as a read: a builder that branches on
      #   a key's presence has used it
      def key?(key)
        @audit.read(path_to(key))
        super
      end
      alias has_key? key?
      alias include? key?
      alias member? key?

      # @return [Object, nil] the nested value, each step counted as a read
      def dig(key, *rest)
        value = self[key]
        rest.empty? || value.nil? ? value : value.dig(*rest)
      end

      # @return [Array] the values, each counted as a read
      def values_at(*keys)
        keys.map { |key| self[key] }
      end

      # Iterating the pairs reads every key (an open map such as additional_properties).
      def each(&block)
        return enum_for(:each) { size } unless block

        each_key { |key| @audit.read(path_to(key)) }
        super
      end
      alias each_pair each

      # @return [Array] the values, every key counted as a read
      def values
        each_key { |key| @audit.read(path_to(key)) }
        super
      end

      # Iterating the values reads every key.
      def each_value(&block)
        return enum_for(:each_value) { size } unless block

        each_key { |key| @audit.read(path_to(key)) }
        super
      end
    end
  end
end
