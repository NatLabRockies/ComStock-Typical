# Model parity assertions shared by the creator's parity suites: two models are the same model when
# they have identical object counts by IDD type, identical object names, and identical field values
# on every object they share by name. Include it in a Minitest::Test.
module ModelParity
  # Assert two models are the same model: identical object counts by IDD type, identical object
  # names, and identical field values on every object the two models share by name.
  #
  # The field comparison exists because counts and names alone let real defects through - a field
  # that is populated in the legacy model and blank in the composed one leaves both counts and names
  # untouched. Two such defects reached EnergyPlus before this check existed: an air-source heat
  # pump's EMS sensor with an empty key name, and a unitary system with a blank controlling zone.
  def assert_model_parity(legacy, composed)
    assert_equal(type_counts(legacy), type_counts(composed), 'object counts by IDD type differ')
    assert_equal(object_names(legacy), object_names(composed), 'object names differ')
    diffs = field_diffs(legacy, composed)
    assert_empty(diffs, "object fields differ:\n  #{diffs.join("\n  ")}")
  end

  def type_counts(model)
    counts = Hash.new(0)
    model.getModelObjects.each { |object| counts[object.iddObjectType.valueName] += 1 }
    counts
  end

  def object_names(model)
    model.getModelObjects.map { |object| object.name.is_initialized ? object.name.get : nil }
         .compact
         .reject { |name| handle_style_name?(name) } # skip non-deterministic handle-style names
         .sort
  end

  def handle_style_name?(name)
    name.match?(/\A\{[0-9a-f-]+\}\z/)
  end

  # Compare every field of each object the two models share, keyed by IDD type and name.
  #
  # @return [Array<String>] one description per differing field
  def field_diffs(legacy, composed)
    composed_objects = objects_by_key(composed)
    objects_by_key(legacy).filter_map do |key, legacy_object|
      composed_object = composed_objects[key]
      next if composed_object.nil?

      object_field_diffs(key, legacy_object, composed_object)
    end.flatten
  end

  # Objects that can be matched across models: those carrying a name someone chose. A name
  # OpenStudio generated ("Curve Biquadratic 3") only records creation order, so two objects sharing
  # one across models are not necessarily the same object and comparing their fields is meaningless.
  # Those are left to the count and name checks.
  def objects_by_key(model)
    model.getModelObjects.each_with_object({}) do |object, hash|
      next unless object.name.is_initialized

      name = object.name.get
      next if handle_style_name?(name) || auto_generated_name?(object, name)
      # An availability manager list is created implicitly with its loop and named after the loop's
      # generated name, which the loop may later be renamed away from - so the list's name records
      # creation order too, and two lists sharing one across models need not be the same list.
      next if implicit_container?(object)

      hash["#{object.iddObjectType.valueName} '#{name}'"] = object
    end
  end

  def object_field_diffs(key, legacy_object, composed_object)
    field_count = [legacy_object.numFields, composed_object.numFields].max
    (0...field_count).filter_map do |index|
      next if field_name(legacy_object, index) == 'Handle'

      legacy_value = field_value(legacy_object, index)
      composed_value = field_value(composed_object, index)
      next if same_value?(legacy_value, composed_value)

      "#{key} field '#{field_name(legacy_object, index)}': legacy #{legacy_value.inspect}, composed #{composed_value.inspect}"
    end
  end

  # Numbers are compared as numbers, so "1" and "1.0" are the same value written two ways.
  def same_value?(legacy_value, composed_value)
    return true if legacy_value == composed_value

    legacy_number = numeric(legacy_value)
    composed_number = numeric(composed_value)
    return false if legacy_number.nil? || composed_number.nil?

    (legacy_number - composed_number).abs < 1.0e-9
  end

  def numeric(value)
    return nil unless value.is_a?(String)

    Float(value)
  rescue ArgumentError, TypeError
    nil
  end

  def field_name(object, index)
    field = object.iddObject.getField(index)
    field.is_initialized ? field.get.name : "field #{index}"
  end

  # A field's value with every object handle resolved to what it points at, so the comparison does
  # not trip over handles - which differ between any two models. Handles appear both as a whole
  # field value (a reference field) and embedded in text (an EMS program line), so they are resolved
  # wherever they occur; that makes an EMS program compare by the objects it drives rather than by
  # its handles.
  def field_value(object, index)
    # returnDefault: a field left empty reports its IDD default, so setting a field to the value it
    # would default to anyway does not read as a difference. Only values that actually differ do.
    raw = object.getString(index, true)
    return nil unless raw.is_initialized

    resolve_handles(raw.get, object.model)
  end

  def resolve_handles(value, model)
    resolved = value.gsub(/\{[0-9a-f-]{36}\}/i) do |handle|
      target = model.getObject(OpenStudio.toUUID(handle))
      target.is_initialized ? reference_label(target.get) : '(unresolved)'
    end
    # A reference field can hold the target's name outright rather than its handle; normalize the
    # generated names the same way, so a reference reads as what it points at rather than as the
    # order its target happened to be created in.
    named = model.getModelObjectByName(resolved)
    named.is_initialized ? reference_label(named.get) : resolved
  end

  # What a reference points at: the target's name, or its type when the name is one OpenStudio
  # generated (node and curve names follow creation order, not whether the model is correct).
  # Undecorated, so a legacy EMS line written with a handle matches a composed one written with
  # the object's own name - the two say the same thing.
  def reference_label(target)
    name = target.name.is_initialized ? target.name.get : nil
    return "(#{target.iddObject.name})" if name.nil? || auto_generated_name?(target, name) || implicit_container?(target)

    name
  end

  # Objects OpenStudio creates on a loop's behalf and names after the loop's generated name: which
  # of them a loop points at says nothing about whether the model is right.
  def implicit_container?(target)
    target.iddObject.name == 'OS:AvailabilityManagerAssignmentList'
  end

  # True when a name is the one OpenStudio assigns by default: the object's type words, optionally
  # followed by a number ("Node 7", "Thermal Zone 1").
  def auto_generated_name?(object, name)
    base = object.iddObject.name.sub(/\AOS:/, '').tr(':', ' ').gsub(/([a-z0-9])([A-Z])/, '\1 \2')
    name.match?(/\A#{Regexp.escape(base)}\s*\d*\z/)
  end
end
