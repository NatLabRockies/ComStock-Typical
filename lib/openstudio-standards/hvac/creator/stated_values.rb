require 'json'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:StatedValues
    # Remembers which values of a model's HVAC an HVAC creator spec stated, so that a standard applied
    # afterwards fills in the rest and leaves those.
    #
    # A builder sets some fields from the spec and others from a default or a packaged preset, and in
    # the model the two look the same. {apply_hvac} therefore records each setter call that carried a
    # stated value, on the object, as the {FEATURE} additional property. The record is part of the
    # model, so it is there in a later measure that opens the saved model.
    #
    # {Keeper} is what makes a standard respect it: {Standard.build} gives it to every standard, and
    # it repeats the recorded calls on an object after each method that replaces sizes, efficiencies,
    # curves or controls. An object with no record, which is every object a system type or a
    # model_add_* method builds, is treated as it was before.
    #
    # The record is of the spec, not of later edits. A measure that means to change a stated value and
    # then applies a standard to the object has to {forget} it first.
    module StatedValues
      # The additional property that holds an object's record, as JSON text.
      FEATURE = 'hvac_stated_values'.freeze

      # Collects the stated values of one build. They are written to the model once it has succeeded.
      class Recorder
        def initialize
          @entries = {}
        end

        # @param object [OpenStudio::Model::ModelObject] the object
        # @return [Hash] its record so far, with the setters whose earlier record has +ended+
        def entry(object)
          @entries[object.handle.to_s] ||= { 'built' => false, 'values' => {}, 'ended' => [] }
        end

        # Write the records to the objects that are still in the model, on top of any they carry.
        #
        # @param model [OpenStudio::Model::Model] the model
        # @param starting_values [Hash] the values of the typical system the spec started from, which
        #   are not stated (see {StatedValues.by_identity})
        # @return [void]
        def write(model, starting_values = {})
          @entries.each do |handle, entry|
            object = model.getModelObject(OpenStudio.toUUID(handle))
            next unless object.is_initialized

            ended = entry['ended']
            entry = StatedValues.changed(object.get, entry, starting_values)
            earlier = StatedValues.record(object.get) || { 'built' => false, 'values' => {} }
            next if entry['values'].empty? && !entry['built'] && (earlier['values'].keys & ended).empty?

            StatedValues.write_record(object.get, 'built' => earlier['built'] || entry['built'],
                                                  'values' => earlier['values'].except(*ended).merge(entry['values']))
          end
          nil
        end
      end

      # Record the stated values the block sets, and write them to the model when it is done.
      #
      # @param model [OpenStudio::Model::Model] the model the block builds in
      # @param starting_values [Hash] the values of the typical system the spec started from
      # @yield the build
      # @return [Object] the block's value
      def self.recording(model, starting_values = {})
        previous = @recorder
        @recorder = Recorder.new
        result = yield
        @recorder.write(model, starting_values)
        result
      ensure
        @recorder = previous
      end

      # Set values the spec does not state: a packaged preset's, a type's defaults.
      #
      # @return [Object] the block's value
      def self.defaults
        previous = @in_defaults
        @in_defaults = true
        yield
      ensure
        @in_defaults = previous
      end

      # Note a setter call a builder made. A default that replaces a stated value ends its record.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param call [Symbol, String] the setter
      # @param args [Array] its arguments
      # @param stated [Boolean] whether the value is one the spec states
      # @return [void]
      def self.note(object, call, args, stated: true)
        return if @recorder.nil? || !call.to_s.match?(/\A(?:set|reset)[A-Z]/) || !recorded_type?(object)

        entry = @recorder.entry(object)
        entry['values'].delete(call.to_s)
        entry['ended'] |= [call.to_s]
        return if !stated || @in_defaults

        packed = args.map { |arg| pack(arg) }
        return if packed.include?(nil)

        entry['values'][call.to_s] = { 'on' => object.class.name.split('::').last, 'args' => packed }
        nil
      end

      # Note that the spec describes an object as a whole, rather than changes one already there.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [void]
      def self.note_built(object)
        @recorder.entry(object)['built'] = true unless @recorder.nil?
        nil
      end

      # The values a spec stated for an object.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [Hash{String=>Array}] setter name => its arguments (a schedule or curve by name)
      def self.of(object)
        ((record(object) || {})['values'] || {}).transform_values do |value|
          value['args'].map { |arg| arg.is_a?(Hash) ? arg['name'] : arg }
        end
      end

      # Whether a spec stated a value.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param setter [String, Regexp] the setter, or a pattern of setters
      # @return [Boolean]
      def self.stated?(object, setter)
        of(object).keys.any? { |name| setter === name } # rubocop:disable Style/CaseEquality
      end

      # Whether an object was built from a spec, which then describes it as a whole.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [Boolean]
      def self.built?(object)
        (record(object) || {})['built'] == true
      end

      # Drop an object's record, so that a standard applied to it later replaces its values. While a spec
      # is built, given setters are dropped from what the spec has stated so far too.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param setters [Array<String>, nil] drop the values of these setters only; nil drops the whole record
      # @return [void]
      def self.forget(object, setters = nil)
        unless @recorder.nil? || setters.nil?
          stated = @recorder.entry(object)
          stated['values'] = stated['values'].except(*setters)
        end
        entry = record(object)
        return nil if entry.nil?

        write_record(object, setters.nil? ? { 'built' => false, 'values' => {} } : entry.merge('values' => entry['values'].except(*setters)))
      end

      # Give an object its record, or none when there is nothing to record.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param entry [Hash] 'built' and 'values'
      # @return [void]
      def self.write_record(object, entry)
        if entry['values'].empty? && !entry['built']
          object.additionalProperties.resetFeature(FEATURE)
        else
          CheckedSetters.checked(object.additionalProperties, stated: false).setFeature(FEATURE, JSON.generate(entry))
        end
        nil
      end

      # Every object of a model with stated values.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @return [Array<Hash>] :object, and :values as {of} gives them, in name order
      def self.all(model)
        objects = model.getAdditionalPropertiess.select { |properties| properties.hasFeature(FEATURE) }.map(&:modelObject)
        objects.sort_by(&:nameString).map { |object| { object: object, values: of(object) } }
      end

      # The records of a model by an identity its objects have in any copy of the model.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @return [Hash{Array=>Hash}] object type and name => the record
      def self.by_identity(model)
        all(model).to_h { |entry| [identity(entry[:object]), record(entry[:object])] }
      end

      # The part of a record that a typical system the spec started from does not have.
      #
      # An object of the typical system is not the spec's to describe as a whole, so a standard may
      # still add to it. A setpoint manager is, once a value of it is changed.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param entry [Hash] its record
      # @param starting_values [Hash] what {by_identity} gives for the typical system
      # @return [Hash] the record without the values that are the typical system's
      def self.changed(object, entry, starting_values)
        typical = starting_values[identity(object)]
        return entry if typical.nil?

        values = entry['values'].reject { |setter, value| typical['values'].key?(setter) && same?(typical['values'][setter], value) }
        manager = object.iddObjectType.valueName.start_with?('OS_SetpointManager')
        { 'built' => entry['built'] && manager && !values.empty?, 'values' => values }
      end

      # Put back the stated values of an object.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [void]
      def self.restore(object)
        values = (record(object) || {})['values']
        return if values.nil?

        values.each do |setter, value|
          args = value['args'].map { |arg| unpack(object.model, arg) }
          if args.any?(&:nil?)
            missing = value['args'].filter_map { |arg| arg['name'] if arg.is_a?(Hash) }.join(', ')
            OpenStudio.logFree(OpenStudio::Warn, BuildContext::LOG_CHANNEL, "#{object.nameString}: the spec's #{setter} #{missing} is no longer in the model, so it was not put back")
            next
          end
          apply(object, value['on'], setter, args, values)
        end
        nil
      end

      # Repeat one recorded call.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param type [String] the class the call was made on
      # @param setter [String] the call
      # @param args [Array] its arguments
      # @param values [Hash] the whole record
      # @return [void]
      def self.apply(object, type, setter, args, values)
        if setter == 'setName'
          # setting a name the object has already is not harmless: it can come back numbered
          object.setName(args[0]) unless object.nameString == args[0]
          return
        end

        typed = object.public_send("to_#{type}").get
        if setter == 'setMotorEfficiency' && typed.respond_to?(:setFanEfficiency) && !values.key?('setFanEfficiency')
          # a fan's total efficiency includes its motor's, so an unstated total follows a stated motor
          OpenstudioStandards::HVAC.fan_change_motor_efficiency(typed, args[0])
        else
          CheckedSetters.checked(typed, stated: false).public_send(setter, *args)
        end
        nil
      rescue ArgumentError => e
        # the standard has been applied to part of the model by now, so a refused value is reported
        # and the rest are still put back
        OpenStudio.logFree(OpenStudio::Warn, BuildContext::LOG_CHANNEL, "#{object.nameString}: a value the spec states was not put back after the standard was applied: #{e.message}")
        nil
      end
      private_class_method :apply

      # The objects of an air loop a standard's loop level methods change.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @return [Array<OpenStudio::Model::ModelObject>]
      def self.air_loop_objects(air_loop)
        objects = [air_loop, air_loop.sizingSystem] + air_loop.availabilityManagers.to_a
        objects += air_loop.supplyComponents.to_a + air_loop.demandComponents.to_a
        oa_system = air_loop.airLoopHVACOutdoorAirSystem
        if oa_system.is_initialized
          controller = oa_system.get.getControllerOutdoorAir
          objects += [controller, controller.controllerMechanicalVentilation] + oa_system.get.oaComponents.to_a + oa_system.get.reliefComponents.to_a
        end
        objects.flat_map { |object| with_parts(object) }.uniq { |object| object.handle.to_s }
      end

      # An object and the ones it contains: the coils and fan of a packaged unit, the reheat coil of a
      # terminal, the stages of a multi-stage coil.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [Array<OpenStudio::Model::ModelObject>]
      def self.with_parts(object)
        parent = object.to_ParentObject
        # a zone or a loop contains more than its equipment
        return [object] if !parent.is_initialized || object.to_ThermalZone.is_initialized || object.to_Loop.is_initialized

        parts = parent.get.children.to_a
        parts += object.stages.to_a if object.respond_to?(:stages)
        [object] + parts.reject { |part| part.handle == object.handle }.flat_map { |part| with_parts(part) }
      end

      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [Hash, nil] 'built' and 'values', or nil when the object has no record
      def self.record(object)
        # asking an object for its additional properties makes them, so look first
        return nil unless object.hasAdditionalProperties

        text = object.additionalProperties.getFeatureAsString(FEATURE)
        text.is_initialized ? JSON.parse(text.get) : nil
      end

      # Whether an object is one a standard changes: not a schedule, curve or construction, nor part of
      # an EnergyManagementSystem.
      #
      # @param object [Object] the object
      # @return [Boolean]
      def self.recorded_type?(object)
        return false unless object.is_a?(OpenStudio::Model::ModelObject)

        !object.is_a?(OpenStudio::Model::ResourceObject) && !object.class.name.match?(/::(?:EnergyManagementSystem|AdditionalProperties|Schedule)/)
      end
      private_class_method :recorded_type?

      # An object's type and name. An object OpenStudio names or leaves unnamed goes by its owner's.
      def self.identity(object)
        type = object.iddObjectType.valueName
        owner = case type
                when 'OS_Sizing_System' then object.to_SizingSystem.get.airLoopHVAC
                when 'OS_Sizing_Plant' then object.to_SizingPlant.get.plantLoop
                when 'OS_Sizing_Zone' then object.to_SizingZone.get.thermalZone
                when 'OS_Controller_MechanicalVentilation' then object.to_ControllerMechanicalVentilation.get.controllerOutdoorAir
                when /\AOS_AvailabilityManager_/
                  loop = object.to_AvailabilityManager.get.loop
                  loop.is_initialized ? loop.get : object
                else object
                end
        [type, owner.nameString]
      end
      private_class_method :identity

      # Whether two recorded calls give the same value; a schedule or a curve is the same by name.
      def self.same?(first, second)
        strip = ->(value) { value['args'].map { |arg| arg.is_a?(Hash) ? arg['name'] : arg } }
        strip.call(first) == strip.call(second)
      end
      private_class_method :same?

      # @param arg [Object] a setter's argument
      # @return [Object, nil] its JSON form, or nil for a reference to equipment or a zone: that is how
      #   the system is put together, which a standard leaves alone
      def self.pack(arg)
        case arg
        when Numeric, String, true, false then arg
        when OpenStudio::Model::Schedule, OpenStudio::Model::Curve
          { 'handle' => arg.handle.to_s, 'name' => arg.nameString, 'kind' => arg.is_a?(OpenStudio::Model::Schedule) ? 'Schedule' : 'Curve' }
        end
      end
      private_class_method :pack

      # @param model [OpenStudio::Model::Model] the model
      # @param arg [Object] what {pack} made
      # @return [Object, nil] the argument, or nil when the schedule or curve is gone
      def self.unpack(model, arg)
        return arg unless arg.is_a?(Hash)

        # by handle, or by name in a model the objects were copied to
        found = model.getModelObject(OpenStudio.toUUID(arg['handle']))
        typed = found.is_initialized ? found.get.public_send("to_#{arg['kind']}") : model.public_send("get#{arg['kind']}ByName", arg['name'])
        typed.is_initialized ? typed.get : nil
      end
      private_class_method :unpack

      # Makes a standard keep the values an HVAC creator spec stated. {Standard.build} extends each
      # standard with it, so the methods of the template's own class are the ones wrapped.
      module Keeper
        # Methods that change one piece of equipment, their first argument.
        EQUIPMENT_METHODS = %i[
          fan_constant_volume_apply_prototype_fan_pressure_rise fan_variable_volume_apply_prototype_fan_pressure_rise
          fan_on_off_apply_prototype_fan_pressure_rise fan_zone_exhaust_apply_prototype_fan_pressure_rise
          prototype_fan_apply_prototype_fan_efficiency fan_apply_standard_minimum_motor_efficiency
          pump_apply_standard_minimum_motor_efficiency pump_variable_speed_control_type
          coil_heating_dx_single_speed_apply_efficiency_and_curves coil_heating_dx_multi_speed_apply_efficiency_and_curves
          coil_cooling_dx_single_speed_apply_efficiency_and_curves coil_cooling_dx_two_speed_apply_efficiency_and_curves
          coil_cooling_dx_multi_speed_apply_efficiency_and_curves
          coil_heating_water_to_air_heat_pump_apply_efficiency_and_curves coil_cooling_water_to_air_heat_pump_apply_efficiency_and_curves
          chiller_electric_eir_apply_efficiency_and_curves boiler_hot_water_apply_efficiency_and_curves
          coil_heating_gas_apply_efficiency_and_curves coil_heating_gas_multi_stage_apply_efficiency_and_curves
          air_conditioner_variable_refrigerant_flow_apply_efficiency_and_curves water_heater_mixed_apply_efficiency
          cooling_tower_single_speed_apply_efficiency_and_curves cooling_tower_two_speed_apply_efficiency_and_curves
          cooling_tower_variable_speed_apply_efficiency_and_curves fluid_cooler_apply_minimum_power_per_flow
          zone_hvac_component_apply_standard_controls
        ].freeze

        # Methods that change an air loop, their first argument, and what is on it.
        AIR_LOOP_METHODS = %i[
          air_loop_hvac_apply_standard_controls air_loop_hvac_apply_economizer_limits air_loop_hvac_apply_economizer_integration
          air_loop_hvac_apply_vav_terminal_minimum_outdoor_air air_loop_hvac_apply_multizone_vav_outdoor_air_sizing
        ].freeze

        EQUIPMENT_METHODS.each do |name|
          define_method(name) do |*args|
            result = super(*args)
            StatedValues.with_parts(args.first).each { |part| StatedValues.restore(part) }
            result
          end
          ruby2_keywords(name) if respond_to?(:ruby2_keywords, true)
        end

        AIR_LOOP_METHODS.each do |name|
          define_method(name) do |*args|
            result = super(*args)
            keep_air_loop_values(args.first)
            result
          end
          ruby2_keywords(name) if respond_to?(:ruby2_keywords, true)
        end

        # Sets the economizer of every air loop.
        def apply_economizers(climate_zone, model)
          result = super
          model.getAirLoopHVACs.each { |air_loop| keep_air_loop_values(air_loop) }
          result
        end

        # The effectiveness of a heat exchanger is one set of values, each with a table the standard's
        # replacement deletes, so a heat exchanger with any of them stated keeps all it has.
        def heat_exchanger_air_to_air_sensible_and_latent_apply_effectiveness(heat_exchanger)
          return true if StatedValues.stated?(heat_exchanger, /Effectiveness/)

          result = super
          StatedValues.restore(heat_exchanger)
          result
        end

        # A spec that describes an air system says what equipment is in it, so a standard does not add
        # an energy recovery ventilator. The effectiveness of one the spec does include is still filled.
        #
        # This is asked right after the availability schedule is set, which the later controls (the
        # outdoor air damper's among them) follow, so the stated schedule goes back on first.
        def air_loop_hvac_energy_recovery_ventilator_required?(air_loop_hvac, climate_zone)
          keep_air_loop_values(air_loop_hvac)
          return false if StatedValues.built?(air_loop_hvac)

          super
        end

        # Demand control ventilation the spec states, on or off, is settled. Asking the standard for it
        # would also change the outdoor air requirements of the loop's zones.
        def air_loop_hvac_demand_control_ventilation_required?(air_loop_hvac, climate_zone)
          oa_system = air_loop_hvac.airLoopHVACOutdoorAirSystem
          if oa_system.is_initialized
            ventilation = oa_system.get.getControllerOutdoorAir.controllerMechanicalVentilation
            return false if StatedValues.stated?(ventilation, 'setDemandControlledVentilation')
          end
          super
        end

        # A reset is a setpoint manager, which would take the place of the one the spec gives.
        def air_loop_hvac_supply_air_temperature_reset_required?(air_loop_hvac, climate_zone)
          return false if air_loop_hvac.supplyOutletNode.setpointManagers.any? { |manager| StatedValues.built?(manager) }

          super
        end

        private

        # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
        # @return [void]
        def keep_air_loop_values(air_loop)
          StatedValues.air_loop_objects(air_loop).each { |object| StatedValues.restore(object) }
          nil
        end
      end
    end
  end
end
