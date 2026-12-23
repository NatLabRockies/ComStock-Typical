require 'set'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:BuildCleanup
    # Takes back what a failed build added to the model.
    #
    # A build that raises part way leaves the objects it had made: loops with half their equipment,
    # whose names are then taken when the corrected spec is applied. {on_failure} removes them, so the
    # model holds the objects it held before.
    #
    # It removes the objects the build added; it does not undo changes to objects that were there.
    # A zone the build took off its old air loop is not put back on it, and an existing air loop keeps
    # the sizing a retrofit entry gave it. A schedule, curve or construction the build added that an
    # object of the model now uses stays, since that object would be left without one. To find the
    # errors in a spec without touching the model at all, use {HVAC.check_hvac_spec}.
    module BuildCleanup
      # Run a build, and remove what it added to the model if it raises.
      #
      # @param model [OpenStudio::Model::Model] the model the block builds in
      # @yield the build
      # @return [Object] the block's value
      # @raise [StandardError] what the block raised, after the removal
      def self.on_failure(model)
        before = model.handles
        begin
          yield
        rescue StandardError
          begin
            left = remove_added(model, before)
            OpenStudio.logFree(OpenStudio::Info, BuildContext::LOG_CHANNEL, "the build failed; #{left} of the objects it added stay, in use by the model") if left.positive?
          rescue StandardError => e
            # the error to report is the build's
            OpenStudio.logFree(OpenStudio::Warn, BuildContext::LOG_CHANNEL, "the build failed, and what it added to the model could not all be removed: #{e.message}")
          end
          raise
        end
      end

      # Remove the objects a model holds beyond the ones it held before.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param before [Array<OpenStudio::UUID>] the handles of the objects to leave
      # @return [Integer] the number of added objects that stay
      def self.remove_added(model, before)
        kept = before.to_set(&:to_s)
        # loops first: removing one removes its equipment and the connections between the two
        remove_all(model, kept) { |object| object.to_Loop.is_initialized }
        # what the other objects use goes after them, once it is clear what still uses it
        remove_all(model, kept) { |object| !object.to_ResourceObject.is_initialized }
        in_use = resources_in_use(model, kept)
        remove_all(model, kept | in_use) { true }
        added(model, kept).size
      end

      # @param model [OpenStudio::Model::Model] the model
      # @param kept [Set<String>] the handles of the objects to leave
      # @return [Array<OpenStudio::Model::ModelObject>] the objects not among them
      def self.added(model, kept)
        model.getModelObjects.reject { |object| kept.include?(object.handle.to_s) }
      end
      private_class_method :added

      # Remove added objects, each before the objects it refers to: a packaged unit before its coils,
      # a coil before its curves. The order matters, because OpenStudio stops the whole process when it
      # reads a unit whose coil is gone. Removing one object can remove others with it, so this goes on
      # in rounds while there is progress.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param kept [Set<String>] the handles of the objects to leave
      # @yield [object] whether to remove an added object
      # @return [void]
      def self.remove_all(model, kept, &block)
        objects = added(model, kept).select(&block)
        until objects.empty?
          # A connection does not count as referring to an object: it refers to the objects at both its
          # ends, which refer to it, and it goes with them.
          referring = objects.reject { |object| object.iddObjectType.valueName == 'OS_Connection' }.to_set { |object| object.handle.to_s }
          round = objects.reject { |object| object.sources.any? { |source| source.handle != object.handle && referring.include?(source.handle.to_s) } }
          break if round.empty?

          round.map(&:handle).each do |handle|
            object = model.getObject(handle)
            object.get.remove if object.is_initialized
          end
          remaining = added(model, kept).select(&block)
          break if remaining.size >= objects.size

          objects = remaining
        end
        nil
      end
      private_class_method :remove_all

      # The added objects that an object to leave now uses, with everything they are made of.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param kept [Set<String>] the handles of the objects to leave
      # @return [Set<String>] their handles
      def self.resources_in_use(model, kept)
        candidates = added(model, kept).to_h { |object| [object.handle.to_s, object] }
        in_use = Set.new
        queue = candidates.values.select { |object| object.sources.any? { |source| kept.include?(source.handle.to_s) } }
        until queue.empty?
          object = queue.shift
          next unless in_use.add?(object.handle.to_s)

          # what it refers to, and the rules of a schedule, which refer to it
          rules = object.sources.select { |source| source.iddObject.name == 'OS:Schedule:Rule' }
          queue.concat((object.targets.to_a + rules).filter_map { |related| candidates[related.handle.to_s] })
        end
        in_use
      end
      private_class_method :resources_in_use
    end
  end
end
