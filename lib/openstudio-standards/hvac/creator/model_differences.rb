module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ModelDifferences
    # Tells whether two models hold the same objects, whatever those are named.
    #
    # {SpecComposer} uses it to check that a spec builds the system it was composed from. The names
    # can differ: a spec written for a zone group ends an object's name with the zone's, where the
    # system type puts it first.
    module ModelDifferences
      # Objects a model has one of, which it makes when they are first asked for. One with nothing in it
      # is no different from none.
      MADE_WHEN_ASKED_FOR = %w[OS_ClimateZones OS_Facility OS_Site OS_SimulationControl OS_Sizing_Parameters].freeze

      # The field of an EnergyManagementSystem sensor that names what it reads.
      KEY_NAME = 'Output Variable or Output Meter Index Key Name'.freeze

      HANDLE = /\{[0-9a-f-]{36}\}/i.freeze

      # What one model has that the other does not.
      #
      # @param expected [OpenStudio::Model::Model] the model to match
      # @param actual [OpenStudio::Model::Model] the model compared with it
      # @return [Array<String>] a line for each object type that differs; empty when the models match
      def self.between(expected, actual)
        left = descriptions(expected)
        right = descriptions(actual)
        (left.keys | right.keys).sort.filter_map do |type|
          missing = subtract(left.fetch(type, []), right.fetch(type, []))
          extra = subtract(right.fetch(type, []), left.fetch(type, []))
          next if missing.empty? && extra.empty?

          line(type, missing, extra)
        end
      end

      # @param type [String] an object type
      # @param missing [Array<Array>] the descriptions only the expected model has
      # @param extra [Array<Array>] the descriptions only the actual model has
      # @return [String]
      def self.line(type, missing, extra)
        return "#{missing.size} #{type} missing, #{extra.size} added" if missing.empty? || extra.empty?

        fields = (missing.first | extra.first) - (missing.first & extra.first)
        names = fields.map(&:first).uniq.first(4).map do |name|
          was, is = [missing.first, extra.first].map { |description| (description.assoc(name) || [])[1] }
          "#{name}: #{is.inspect} instead of #{was.inspect}"
        end
        counts = missing.size == extra.size ? "#{missing.size} #{type} differ" : "#{missing.size} #{type} missing, #{extra.size} added"
        "#{counts} (#{names.join('; ')})"
      end
      private_class_method :line

      # The elements of one list that are not in another, counting repeats.
      def self.subtract(list, other)
        counts = other.tally
        list.reject { |element| counts[element].to_i.positive? && (counts[element] -= 1) }
      end
      private_class_method :subtract

      # @param model [OpenStudio::Model::Model] the model
      # @return [Hash{String=>Array}] object type => a description of each object of the type
      def self.descriptions(model)
        found = Hash.new { |hash, type| hash[type] = [] }
        model.getModelObjects.each do |object|
          description = object.to_AdditionalProperties.is_initialized ? features(object.to_AdditionalProperties.get) : fields(object) + layout(object)
          type = object.iddObjectType.valueName
          next if description.nil? || (description.empty? && MADE_WHEN_ASKED_FOR.include?(type))

          found[type] << description
        end
        found
      end
      private_class_method :descriptions

      # What is on a loop, in order, and for an air loop the zones it serves and the programs that decide
      # when it runs. The fields say only what kind of object each is connected to, which is the same for
      # two loops with their zones exchanged.
      def self.layout(object)
        air_loop = object.to_AirLoopHVAC
        plant_loop = object.to_PlantLoop
        return [] unless air_loop.is_initialized || plant_loop.is_initialized

        zones = air_loop.is_initialized ? air_loop.get.thermalZones.map(&:nameString).sort : []
        loop = air_loop.is_initialized ? air_loop.get : plant_loop.get
        sides = { 'supply side' => loop.supplyComponents, 'demand side' => loop.demandComponents }.map do |side, components|
          types = components.map { |component| component.iddObjectType.valueName }.reject { |type| type == 'OS_Node' }
          # parallel branches are in the order they were made, which is no difference
          [side, types.tally.sort]
        end
        control = air_loop.is_initialized ? control_programs(air_loop.get.availabilitySchedule) : []
        sides + [['zones', zones], ['availability control', control]]
      end
      private_class_method :layout

      # The EnergyManagementSystem programs that set a schedule.
      def self.control_programs(schedule)
        actuators = schedule.sources.filter_map do |source|
          actuator = source.to_EnergyManagementSystemActuator
          actuator.get if actuator.is_initialized
        end
        return [] if actuators.empty?

        # a program can hold an object's name or its handle
        named = Regexp.union(actuators.flat_map { |actuator| [/(?<!\w)#{Regexp.escape(actuator.nameString)}(?!\w)/, actuator.handle.to_s] })
        schedule.model.getEnergyManagementSystemPrograms.select { |program| program.body.match?(named) }.map { |program| program_text(program) }.sort
      end
      private_class_method :control_programs

      # A program with what each sensor reads and each actuator sets in place of its name.
      def self.program_text(program)
        model = program.model
        program.body.gsub(/#{HANDLE}|[A-Za-z_]\w*/) do |word|
          object = word.start_with?('{') ? model.getModelObject(OpenStudio.toUUID(word)) : ems_object(model, word)
          object.is_initialized ? ems_word(object.get) : word
        end
      end
      private_class_method :program_text

      # A sensor or an actuator of a name, as an optional.
      def self.ems_object(model, name)
        sensor = model.getEnergyManagementSystemSensorByName(name)
        sensor.is_initialized ? sensor : model.getEnergyManagementSystemActuatorByName(name)
      end
      private_class_method :ems_object

      def self.ems_word(object)
        sensor = object.to_EnergyManagementSystemSensor
        actuator = object.to_EnergyManagementSystemActuator
        if sensor.is_initialized then "{#{sensor.get.outputVariableOrMeterName} of #{sensed(sensor.get.keyName, object.model)}}"
        elsif actuator.is_initialized then "{#{actuator.get.actuatedComponentType} #{actuator.get.actuatedComponentControlType}}"
        else kind(object)
        end
      end
      private_class_method :ems_word

      # What a sensor reads. A node is named for the component beside it, so it reads as what it is
      # between, with the zone when that is a part of the zone's equipment.
      def self.sensed(name, model)
        node = model.getNodeByName(name)
        return normal(name, model) if node.empty?

        sides = [node.get.inletModelObject, node.get.outletModelObject].map do |side|
          next '{none}' if side.empty?

          component = side.get.to_HVACComponent
          unit = component.is_initialized ? component.get.containingZoneHVACComponent : component
          zone = unit.is_initialized ? unit.get.thermalZone : unit
          zone.is_initialized ? "#{kind(side.get)} in #{zone.get.nameString}" : kind(side.get)
        end
        "node from #{sides.join(' to ')}"
      end
      private_class_method :sensed

      # The additional properties of an object, without the record of its stated values, which is about
      # the spec and not the system, and without when a schedule was made.
      def self.features(properties)
        names = properties.featureNames.reject { |name| name == StatedValues::FEATURE || name.start_with?('date_parent_object_') }.sort
        return nil if names.empty?

        names.map do |name|
          value = [properties.getFeatureAsString(name), properties.getFeatureAsDouble(name), properties.getFeatureAsInteger(name),
                   properties.getFeatureAsBoolean(name)].find(&:is_initialized)
          [name, value&.get]
        end
      end
      private_class_method :features

      # The fields of an object as name and value, but for its handle and name. An empty field is left
      # out: it has its default.
      def self.fields(object)
        program = object.to_EnergyManagementSystemProgram
        return [['Program', program_text(program.get)]] if program.is_initialized

        sensor = object.to_EnergyManagementSystemSensor.is_initialized
        idd = object.iddObject
        # the name of each field, which is slow to ask for and the same for every object of a type
        labels = (@labels ||= {})[idd.type.valueName] ||= []
        (0...object.numFields).filter_map do |index|
          name = labels[index] ||= label(idd, index)
          next if %w[Handle Name].include?(name)

          # a reference reads as the name of the object it is to, which is not compared
          target = object.getTarget(index)
          value = object.getString(index, true)
          text = if sensor && name == KEY_NAME then sensed(object.getString(index, true).get, object.model)
                 elsif target.is_initialized then kind(object.model.getModelObject(target.get.handle).get)
                 elsif value.is_initialized then normal(value.get, object.model)
                 else ''
                 end
          text == '' ? nil : [name, text]
        end
      end
      private_class_method :fields

      def self.label(idd, index)
        field = idd.getField(index)
        name = field.is_initialized ? field.get.name : 'Field'
        idd.isExtensibleField(index) || !field.is_initialized ? "#{name} #{index}" : name
      end
      private_class_method :label

      # A field's value in a form two models can share: a number to seven digits, and an object by its
      # type (a schedule, a construction or a zone by its name too, since those are not renamed).
      def self.normal(value, model)
        return Float(value).then { |number| number.zero? ? 0.0 : number.round(6 - Math.log10(number.abs).floor) } if value.match?(/\A-?\d+\.?\d*(?:e[+-]?\d+)?\z/i)

        value.gsub(HANDLE) do |handle|
          target = model.getModelObject(OpenStudio.toUUID(handle))
          target.is_initialized ? kind(target.get) : '{none}'
        end
      end
      private_class_method :normal

      # What an object referred to is, as both models can say it. An EnergyManagementSystem sensor may
      # give a zone by its handle or by its name, so a name stands alone. A schedule a program sets is
      # there for the program and named for what it controls, so its name says nothing.
      def self.kind(object)
        type = object.iddObject.type.valueName
        # OpenStudio numbers the days of a schedule in the order they are made
        day = object.to_ScheduleDay
        return "{#{type} #{day.get.times.map(&:totalHours).zip(day.get.values).inspect}}" if day.is_initialized
        return "{#{type}}" if object.to_ScheduleConstant.is_initialized && object.sources.any? { |source| source.iddObject.type.valueName == 'OS_EnergyManagementSystem_Actuator' }

        type.match?(/Schedule(?!TypeLimits)|Construction|Material|ThermalZone|\AOS_Space/) && object.name.is_initialized ? object.name.get : "{#{type}}"
      end
      private_class_method :kind
    end
  end
end
