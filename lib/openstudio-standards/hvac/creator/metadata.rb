require 'json'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:Metadata
    # What a spec says about an object that is not a property of it: the equipment tags it was
    # written from, the pages of a report, an inventory row.
    #
    # A spec object takes a +metadata+ object of any JSON. The creator builds nothing from it and
    # records it on the model object as the +metadata+ additional property, as JSON text, so that
    # what was built can be traced back to what it was built from, and a later step can find an
    # object by what it stands for rather than by its name:
    #
    #   { "obj_type": "BoilerHotWater", "name": "Boiler 2", "metadata": { "tags": ["B-2"], "pages": [14] } }
    #
    # Nothing inside +metadata+ is a creator key: a +name+ in it names nothing, a zone group entry
    # does not split its numbers or rename its strings, and a reference in it is not resolved.
    module Metadata
      extend CheckedSetters

      # The additional property of a model object that holds its metadata, as JSON text.
      FEATURE = 'metadata'.freeze

      # The additional property of the Building that holds the metadata of the spec as a whole.
      BUILDING_FEATURE = 'hvac_metadata'.freeze

      # The spec key.
      KEY = :metadata

      # Record the metadata a spec object gives on the model object built from it.
      #
      # @param object [OpenStudio::Model::ModelObject] the model object
      # @param spec [Hash] the spec object it was built from
      # @param feature [String] the additional property to write
      # @return [void]
      # @raise [ArgumentError] when metadata is not an object
      def self.record(object, spec, feature: FEATURE)
        return unless spec.respond_to?(:key?) && spec.key?(KEY)

        metadata = spec[KEY]
        return if metadata.nil?
        raise ArgumentError, "metadata is an object of names and values, got #{metadata.inspect}" unless metadata.is_a?(Hash)

        checked(object.additionalProperties, KEY).setFeature(feature, JSON.generate(plain(metadata)))
        nil
      end

      # The metadata a model object carries.
      #
      # @param object [OpenStudio::Model::ModelObject] the model object
      # @param feature [String] the additional property to read
      # @return [Hash, nil] the metadata with string keys, or nil when the object carries none
      def self.of(object, feature: FEATURE)
        # asking an object for its additional properties makes them, so look first
        return nil unless object.hasAdditionalProperties

        text = object.additionalProperties.getFeatureAsString(feature)
        text.is_initialized ? JSON.parse(text.get) : nil
      end

      # The model objects that carry metadata in which a key holds a value, or lists it: the objects
      # built from the equipment tag 'B-2' are +find(model, 'tags', 'B-2')+.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param key [String] a key of the metadata
      # @param value [Object] the value, or a member of the list the key holds
      # @return [Array<OpenStudio::Model::ModelObject>] the objects, in name order
      def self.find(model, key, value)
        model.getAdditionalPropertiess.filter_map do |properties|
          next unless properties.hasFeature(FEATURE)

          held = JSON.parse(properties.getFeatureAsString(FEATURE).get)[key.to_s]
          properties.modelObject if held == value || (held.is_a?(Array) && held.include?(value))
        end.sort_by(&:nameString)
      end

      # A plain copy of a metadata object. Every key of it counts as read: the creator has done with
      # it all it does with metadata.
      #
      # @param node [Object] a hash, array, or scalar
      # @return [Object] the copy, with string keys
      def self.plain(node)
        case node
        when Hash
          copy = {}
          node.each { |key, value| copy[key.to_s] = plain(value) }
          copy
        when Array then node.map { |element| plain(element) }
        else node
        end
      end
    end
  end
end
