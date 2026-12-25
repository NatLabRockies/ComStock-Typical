require 'English'

# Loads the pre-conversion HVAC creators under a separate namespace, so the parity tests compare the
# creator factory against the imperative implementation it replaced.
#
# Without this the parity suite is tautological: once a +model_add_*+ method delegates to its
# composer, +model_add_psz_ac+ *is* +Composers.psz_ac+, and comparing the two proves nothing. This
# extracts the files as they stood before the cutover and evaluates them as
# +LegacyHvacReference::HVAC+:
#
# - +create_hvac_system.rb+, the system creators (+model_add_*+), and
# - every +hvac/components/*.rb+ file that defined a component creator (+create_boiler_hot_water+,
#   +create_coil_cooling_dx_single_speed+, +create_typical_fan+, ...).
#
# Both are pinned because the component builders replaced the component creators too: a legacy
# system creator resolves its +create_*+ calls inside the reference, so the parity diff compares the
# whole old construction - curve sets, presets and defaults included - with the new one. Everything
# else (curve helpers, unit conversions, fan and pump queries, the Standard class) resolves to the
# live module, which is what parity means: the same shared building blocks, assembled the old way.
#
# The source comes from git rather than a vendored copy so the reference cannot drift and no large
# duplicate file enters the repository. When the commit is not reachable (a shallow clone, or the
# branch history rewritten), {LegacyReference.available?} is false and the parity tests skip rather
# than fail: a missing reference means "not verified here", not "the composer is wrong".
module LegacyReference
  # The commit the cutover started from - the last state in which every model_add_* method still
  # held its imperative body and every component creator still existed.
  PRE_CUTOVER_COMMIT = 'hvac-creator-pre-cutover'.freeze
  SYSTEM_SOURCE_PATH = 'lib/openstudio-standards/hvac/create_hvac_system.rb'.freeze
  COMPONENTS_DIR = 'lib/openstudio-standards/hvac/components'.freeze

  class << self
    # @return [Boolean] whether the pinned legacy implementation could be loaded
    def available?
      load!
      @available
    end

    # @return [String, nil] why the reference is unavailable, for the skip message
    def unavailable_reason
      load!
      @unavailable_reason
    end

    # @return [Module] the pinned legacy HVAC module
    def hvac
      raise "legacy reference unavailable: #{unavailable_reason}" unless available?

      LegacyHvacReference::HVAC
    end

    # @return [Array<String>] the component creator method names the reference pins
    def component_creators
      load!
      @component_creators || []
    end

    private

    def repo_root
      File.expand_path('../../../..', __dir__)
    end

    def load!
      return unless @available.nil?

      sources = read_sources
      if sources.nil?
        @available = false
        warn "legacy_reference: #{@unavailable_reason}; the composer parity tests will skip"
        return
      end

      @component_creators = sources.reject { |path, _| path == SYSTEM_SOURCE_PATH }
                                   .flat_map { |_, source| source.scan(/def self\.(create_\w+)/).flatten }
                                   .uniq
      @system_creators = sources.assoc(SYSTEM_SOURCE_PATH).last.scan(/def self\.(model_\w+)/).flatten.uniq
      begin
        sources.each do |path, source|
          # Evaluated under the live file's absolute path, so a creator that finds its packaged data
          # relative to __FILE__ (create_typical_fan reads data/fans.json) still finds it.
          # rubocop:disable Security/Eval
          eval(namespaced(source), TOPLEVEL_BINDING, File.join(repo_root, path))
          # rubocop:enable Security/Eval
        end
        @available = true
      rescue StandardError, SyntaxError => e
        @available = false
        @unavailable_reason = "could not evaluate the pinned source: #{e.class}: #{e.message}"
        warn "legacy_reference: #{@unavailable_reason}; the composer parity tests will skip"
      end
    end

    # @return [Array<Array(String, String)>, nil] [path, source] pairs, system creators last
    def read_sources
      listing = git('ls-tree', '--name-only', "#{PRE_CUTOVER_COMMIT}:#{COMPONENTS_DIR}")
      return nil if listing.nil?

      component_sources = listing.lines.map(&:strip).select { |name| name.end_with?('.rb') }.filter_map do |name|
        path = "#{COMPONENTS_DIR}/#{name}"
        source = git('show', "#{PRE_CUTOVER_COMMIT}:#{path}")
        return nil if source.nil?

        [path, source] if source.include?('def self.create_')
      end
      system_source = git('show', "#{PRE_CUTOVER_COMMIT}:#{SYSTEM_SOURCE_PATH}")
      return nil if system_source.nil?

      component_sources + [[SYSTEM_SOURCE_PATH, system_source]]
    end

    def git(*args)
      output = IO.popen(['git', '-C', repo_root, *args], err: File::NULL, &:read)
      unless $CHILD_STATUS.respond_to?(:success?) && $CHILD_STATUS.success?
        @unavailable_reason = "commit #{PRE_CUTOVER_COMMIT} is not reachable from this checkout"
        return nil
      end

      output
    end

    # Rehome the module, and with it every call between the pinned methods, so a legacy system
    # creator that builds on a legacy component creator stays entirely within the reference. A method
    # the pinned files do not define, such as a radiant control, is the live module's.
    def namespaced(source)
      rehomed = source.sub(/^module OpenstudioStandards\b/, 'module LegacyHvacReference')
                      .gsub(/OpenstudioStandards::HVAC\.(#{@system_creators.join('|')})\b/, 'LegacyHvacReference::HVAC.\1')
      return rehomed if @component_creators.empty?

      rehomed.gsub(/OpenstudioStandards::HVAC\.(#{@component_creators.join('|')})\b/, 'LegacyHvacReference::HVAC.\1')
    end
  end
end
