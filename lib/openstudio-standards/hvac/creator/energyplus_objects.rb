require 'json'

module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:EnergyPlusObjects
    # What an OpenStudio model cannot hold, carried on the model and written into the EnergyPlus
    # input after forward translation.
    #
    # OpenStudio has no steam coil, steam radiator, steam pipe or condensate pump, and none of the
    # EnergyPlus fault objects. The creator builds what it can and tags it:
    #
    # - A stand-in is an object the model can hold, built in place of one it cannot: a hot water
    #   boiler for a steam boiler, a hot water coil for a steam coil. It carries the additional
    #   property +energyplus_stand_in+, a JSON object with +becomes+ (the EnergyPlus object it
    #   stands for) and the values only that object has. The model runs as it is, as a hot water
    #   equivalent.
    # - A fault is carried by the object it is a fault of, in the additional property
    #   +energyplus_faults+: a JSON array, one object per fault, with its EnergyPlus +fault_type+,
    #   its +name+, its +fault_id+ and its +fields+ by EnergyPlus field name.
    #
    # {apply} takes the model and the EnergyPlus workspace translated from it, replaces every
    # stand-in and adds every fault. An EnergyPlus measure calls it with the model the workflow
    # translated (+runner.lastOpenStudioModel+). What it reads from a stand-in it reads from the
    # workspace, so a change a later measure made to the stand-in (a boiler efficiency, say) is
    # the replacement's too.
    module EnergyPlusObjects
      # The additional property a stand-in carries.
      STAND_IN_FEATURE = 'energyplus_stand_in'.freeze
      # The additional property the target of a fault carries.
      FAULTS_FEATURE = 'energyplus_faults'.freeze
      # The additional property an EnergyManagementSystem program carries when it models a fault.
      FAULT_ID_FEATURE = 'fault_id'.freeze

      # The plant loop objects a steam loop takes, by the type of its stand-in.
      STEAM_COMPONENTS = {
        'Pipe:Adiabatic' => :steam_pipe,
        'Pump:VariableSpeed' => :condensate_pump,
        'Pump:ConstantSpeed' => :condensate_pump,
        'HeaderedPumps:VariableSpeed' => :condensate_pump,
        'HeaderedPumps:ConstantSpeed' => :condensate_pump,
        'Boiler:HotWater' => :steam_boiler,
        'DistrictHeating:Water' => :district_steam,
        'Coil:Heating:Water' => :steam_coil,
        'ZoneHVAC:Baseboard:Convective:Water' => :steam_baseboard
      }.freeze

      # Steam at 100 C, for the steam flow of a coil with a stated capacity: latent heat (J/kg),
      # density of the vapor (kg/m3) and specific heat of the condensate (J/kg-K).
      STEAM_LATENT_HEAT = 2_257_000.0
      STEAM_DENSITY = 0.5977
      CONDENSATE_SPECIFIC_HEAT = 4216.0

      # The maximum operating pressure of a steam boiler whose spec gives none (Pa, absolute): the
      # default of the EnergyPlus object, 8.5 psi gauge.
      DEFAULT_BOILER_PRESSURE_PA = 160_000.0

      # The model object an EnergyPlus fault object names, and how its field for it is filled.
      # +target+ is what a fault_info entry selects: the outdoor air controller of an air system, a
      # component by name, or the thermostat or humidistat of a zone. +types+ are the EnergyPlus
      # object types the fault takes, for a fault whose object has no type field of its own.
      FAULT_TYPES = {
        'FaultModel:TemperatureSensorOffset:OutdoorAir' => { target: :outdoor_air_controller },
        'FaultModel:HumiditySensorOffset:OutdoorAir' => { target: :outdoor_air_controller },
        'FaultModel:EnthalpySensorOffset:OutdoorAir' => { target: :outdoor_air_controller },
        'FaultModel:TemperatureSensorOffset:ReturnAir' => { target: :outdoor_air_controller },
        'FaultModel:EnthalpySensorOffset:ReturnAir' => { target: :outdoor_air_controller },
        'FaultModel:TemperatureSensorOffset:ChillerSupplyWater' => { target: :component },
        'FaultModel:TemperatureSensorOffset:CoilSupplyAir' => { target: :component },
        'FaultModel:TemperatureSensorOffset:CondenserSupplyWater' => { target: :component },
        'FaultModel:Fouling:Boiler' => { target: :component },
        'FaultModel:Fouling:Chiller' => { target: :component },
        'FaultModel:Fouling:CoolingTower' => { target: :component },
        'FaultModel:Fouling:EvaporativeCooler' => { target: :component },
        'FaultModel:Fouling:Coil' => { target: :component, types: ['Coil:Heating:Water', 'Coil:Cooling:Water'] },
        'FaultModel:ThermostatOffset' => { target: :zone, types: ['ZoneControl:Thermostat'] },
        'FaultModel:HumidistatOffset' => { target: :zone, types: ['ZoneControl:Humidistat'] }
      }.freeze

      # The fields of a fault object that name its target, beside those ending in 'Object Name'.
      TARGET_NAME_FIELDS = ['Thermostat Name', 'Humidistat Name', 'Coil Name'].freeze

      # ---------------------------------------------------------------------------------------
      # Tags: written by the creator, read at translation
      # ---------------------------------------------------------------------------------------

      # Mark a model object as the stand-in for an EnergyPlus object the model cannot hold.
      #
      # @param object [OpenStudio::Model::ModelObject] the stand-in
      # @param becomes [String] the EnergyPlus object type it stands for
      # @param values [Hash] the values only that object has, in SI units; nil values are left out
      # @return [void]
      def self.tag_stand_in(object, becomes, values = {})
        payload = { 'becomes' => becomes }.merge(values.transform_keys(&:to_s).compact)
        CheckedSetters.checked(object.additionalProperties).setFeature(STAND_IN_FEATURE, JSON.generate(payload))
        nil
      end

      # What a model object stands in for.
      #
      # @param object [OpenStudio::Model::ModelObject] a model object
      # @return [Hash, nil] the tag, with +becomes+ and its values, or nil for an object that is itself
      def self.stand_in(object)
        text = feature(object, STAND_IN_FEATURE)
        text.nil? ? nil : JSON.parse(text)
      end

      # A string additional property of a model object. Asking an object for its additional
      # properties makes it an empty set of them, so one that has none is not asked.
      #
      # @param object [OpenStudio::Model::ModelObject] a model object
      # @param name [String] the property
      # @return [String, nil] its value, nil when the object does not carry it
      def self.feature(object, name)
        return nil unless object.hasAdditionalProperties

        value = object.additionalProperties.getFeatureAsString(name)
        value.is_initialized ? value.get : nil
      end

      # Record a fault on the model object it is a fault of.
      #
      # @param object [OpenStudio::Model::ModelObject] the target of the fault
      # @param fault [Hash] the fault: fault_type, name, fault_id, fields by EnergyPlus field name
      # @return [void]
      def self.tag_fault(object, fault)
        all = faults(object) + [JSON.parse(JSON.generate(fault))]
        CheckedSetters.checked(object.additionalProperties).setFeature(FAULTS_FEATURE, JSON.generate(all))
        nil
      end

      # The faults a model object carries.
      #
      # @param object [OpenStudio::Model::ModelObject] a model object
      # @return [Array<Hash>] its faults, empty for an object with none
      def self.faults(object)
        text = feature(object, FAULTS_FEATURE)
        text.nil? ? [] : JSON.parse(text)
      end

      # Every model object that carries a tag.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @return [Array<OpenStudio::Model::ModelObject>] the tagged objects, by name
      def self.tagged_objects(model)
        model.getAdditionalPropertiess
             .select { |properties| properties.hasFeature(STAND_IN_FEATURE) || properties.hasFeature(FAULTS_FEATURE) }
             .map(&:modelObject)
             .sort_by { |object| object.nameString }
      end

      # The EnergyPlus object type a model object is written as: what it stands for when it is a
      # stand-in, and otherwise its own type, which EnergyPlus names as OpenStudio does less 'OS:'.
      #
      # @param object [OpenStudio::Model::ModelObject] a model object
      # @return [String] the EnergyPlus object type
      def self.energyplus_type(object)
        tag = stand_in(object)
        tag ? tag['becomes'] : object.iddObject.name.sub(/\AOS:/, '')
      end

      # The EnergyPlus object types a fault takes as its target.
      #
      # @param fault_type [String] the EnergyPlus fault object type
      # @return [Array<String>] the types: those the fault type lists itself, or the choices of the
      #   fault object's own type field
      def self.fault_target_types(fault_type)
        listed = FAULT_TYPES.fetch(fault_type)[:types]
        return listed unless listed.nil?

        idd_object = energyplus_idd.getObject(fault_type.to_IddObjectType).get
        type_field = (0...idd_object.numFields).map { |index| idd_object.getField(index).get }.find { |field| field.name.end_with?('Object Type') }
        type_field.keys.map(&:name)
      end

      # @return [OpenStudio::IddFileAndFactoryWrapper] the EnergyPlus IDD of this OpenStudio
      def self.energyplus_idd
        @energyplus_idd ||= OpenStudio::IddFileAndFactoryWrapper.new('EnergyPlus'.to_IddFileType)
      end

      # What a built model carries that the EnergyPlus input could not take: a steam object that is
      # not on a steam loop, a steam loop with a component that has no steam form, a fault on an
      # object its fault object does not take.
      #
      # @param model [OpenStudio::Model::Model] the model, built
      # @return [Array<String>] one message for each
      def self.check(model)
        problems = []
        steam_loops = model.getPlantLoops.select { |loop| (stand_in(loop) || {})['fluid_type'] == 'Steam' }
        tagged_objects(model).each do |object|
          tag = stand_in(object)
          unless tag.nil? || tag['becomes'] == 'PlantLoop'
            loop = stand_in_loop(object)
            unless loop && steam_loops.any? { |steam| steam.handle == loop.handle }
              on = loop ? "is on plant loop '#{loop.nameString}', which is not a steam loop" : 'is on no plant loop'
              problems << "'#{object.nameString}' is a #{tag['becomes']} and #{on}: a steam object is served by a plant loop with fluid_type Steam"
            end
          end
          EnergyPlusObjects.faults(object).each do |fault|
            allowed = fault_target_types(fault['fault_type'])
            next if FAULT_TYPES[fault['fault_type']][:target] == :zone || allowed.any? { |type| type.casecmp?(energyplus_type(object)) }

            problems << "fault '#{fault['fault_id']}': #{fault['fault_type']} cannot be on '#{object.nameString}', a #{energyplus_type(object)}: " \
                        "the fault takes #{allowed.join(', ')}"
          end
        end
        steam_loops.each do |loop|
          (loop.supplyComponents + loop.demandComponents).each do |component|
            type = component.iddObject.name
            next if type =~ /\AOS:(Node|Pipe:Adiabatic|Connector:|Pump:|HeaderedPumps:)/

            holder = component.to_CoilHeatingWaterBaseboard.is_initialized ? component.to_CoilHeatingWaterBaseboard.get.containingZoneHVACComponent : nil
            next if stand_in(holder&.is_initialized ? holder.get : component)

            problems << "'#{component.nameString}' (#{type.sub(/\AOS:/, '')}) is on steam loop '#{loop.nameString}' and is not a steam object: " \
                        'a steam loop serves CoilHeatingSteam and ZoneHVACBaseboardRadiantConvectiveSteam, from BoilerSteam and DistrictHeatingSteam'
          end
        end
        problems
      end

      # The plant loop a stand-in is on: its own, or for a zone unit that of its coil.
      #
      # @param object [OpenStudio::Model::ModelObject] a stand-in
      # @return [OpenStudio::Model::PlantLoop, nil] the loop, nil when it is on none
      def self.stand_in_loop(object)
        baseboard = object.to_ZoneHVACBaseboardConvectiveWater
        object = baseboard.get.heatingCoil if baseboard.is_initialized
        component = object.to_HVACComponent
        return nil unless component.is_initialized

        loop = component.get.plantLoop
        loop.is_initialized ? loop.get : nil
      end

      # ---------------------------------------------------------------------------------------
      # Translation
      # ---------------------------------------------------------------------------------------

      # Write what a model carries for EnergyPlus into the workspace translated from it: every steam
      # loop in place of its hot water stand-in, and every fault.
      #
      # @param model [OpenStudio::Model::Model] the model the workspace was translated from
      # @param workspace [OpenStudio::Workspace] the EnergyPlus workspace, changed in place
      # @param stand_ins [Boolean] replace the stand-ins; false leaves the hot water equivalent
      # @param faults [Boolean] add the faults; false gives the building with none of them
      # @param exclude_fault_ids [Array<String>] the fault_id of each fault to leave out
      # @return [Array<String>] what was done, one line per loop and per fault
      # @raise [ArgumentError] when a tagged object is not in the workspace as the tag expects
      def self.apply(model, workspace, stand_ins: true, faults: true, exclude_fault_ids: [])
        report = []
        tagged = tagged_objects(model)
        if stand_ins
          tagged.each do |object|
            tag = stand_in(object)
            next unless tag && tag['becomes'] == 'PlantLoop' && tag['fluid_type'] == 'Steam'

            report << SteamLoop.new(model, workspace).convert(object, tag)
          end
        end
        left_out = ->(fault_id) { !faults || exclude_fault_ids.map(&:to_s).include?(fault_id.to_s) }
        tagged.each do |object|
          EnergyPlusObjects.faults(object).each do |fault|
            if left_out.call(fault['fault_id'])
              report << "fault #{fault['fault_id']} left out: #{fault['fault_type']} '#{fault['name']}'"
            else
              report << add_fault(model, workspace, object, fault)
            end
          end
        end
        model.getEnergyManagementSystemPrograms.sort_by(&:nameString).each do |program|
          fault_id = feature(program, FAULT_ID_FEATURE)
          next if fault_id.nil?

          if left_out.call(fault_id)
            remove_program(workspace, program.nameString)
            report << "fault #{fault_id} left out: EnergyManagementSystem program '#{program.nameString}'"
          else
            report << "fault #{fault_id}: EnergyManagementSystem program '#{program.nameString}'"
          end
        end
        report
      end

      # Take an EnergyManagementSystem program out of the workspace, and out of the calling managers
      # that call it; a manager left with no program goes too.
      #
      # @param workspace [OpenStudio::Workspace] the EnergyPlus workspace
      # @param name [String] the program's name
      # @return [void]
      def self.remove_program(workspace, name)
        program = find(workspace, 'EnergyManagementSystem:Program', name)
        return if program.nil?

        workspace.getObjectsByType('EnergyManagementSystem:ProgramCallingManager'.to_IddObjectType).each do |manager|
          programs = (2...manager.numFields).map { |index| manager.getString(index).to_s }
          next unless programs.any? { |called| called.casecmp?(name) }

          kept = programs.reject { |called| called.casecmp?(name) || called.empty? }
          head = [manager.nameString, manager.getString(1).to_s]
          manager.remove
          add(workspace, 'EnergyManagementSystem:ProgramCallingManager', head + kept) unless kept.empty?
        end
        program.remove
        nil
      end

      # The value of a workspace object's field, by the field's name.
      #
      # @param object [OpenStudio::WorkspaceObject] the object
      # @param field_name [String] the EnergyPlus field name
      # @return [String, nil] the value as written, nil when the field is empty or absent
      def self.value(object, field_name)
        index = field_index(object.iddObject, field_name)
        return nil if index.nil? || index >= object.numFields

        text = object.getString(index, false, true)
        text.is_initialized && !text.get.empty? ? text.get : nil
      end

      # The index of a field in an EnergyPlus object type, by name.
      #
      # @param idd_object [OpenStudio::IddObject] the object type
      # @param field_name [String] the field name
      # @return [Integer, nil] the index, nil when the type has no such field
      def self.field_index(idd_object, field_name)
        (0...idd_object.numFields).find { |index| idd_object.getField(index).get.name.casecmp?(field_name) }
      end

      # One workspace object by type and name.
      #
      # @param workspace [OpenStudio::Workspace] the workspace
      # @param type [String] the EnergyPlus object type
      # @param name [String] the name
      # @return [OpenStudio::WorkspaceObject, nil] the object, nil when the workspace has none
      def self.find(workspace, type, name)
        workspace.getObjectsByType(type.to_IddObjectType).find { |object| object.nameString.casecmp?(name) }
      end

      # Add an object written as EnergyPlus input text.
      #
      # @param workspace [OpenStudio::Workspace] the workspace
      # @param type [String] the EnergyPlus object type
      # @param fields [Array] the field values in order; nil is an empty field
      # @return [OpenStudio::WorkspaceObject] the object added
      # @raise [ArgumentError] when OpenStudio cannot read or add the object
      def self.add(workspace, type, fields)
        text = "#{type},\n#{fields.map { |field| "  #{field}" }.join(",\n")};"
        idf_object = OpenStudio::IdfObject.load(text)
        raise ArgumentError, "cannot read as EnergyPlus input:\n#{text}" unless idf_object.is_initialized

        added = CheckedSetters.checked(workspace).addObject(idf_object.get)
        raise ArgumentError, "the EnergyPlus workspace refused:\n#{text}" unless added.is_initialized

        object = added.get
        fields.each_with_index do |field, index|
          next if field.nil? || field.to_s.empty? || !object.getString(index, false, true).to_s.empty?

          name_unresolved(workspace, object, index, field.to_s)
        end
        object
      end

      # Write a name the workspace dropped on adding an object. A workspace keeps a name in a field
      # that refers to another object only when the EnergyPlus IDD lists that object as one the field
      # may name, and the IDD does not for a steam radiator's design object. EnergyPlus itself reads
      # the name, so it is written with the workspace's checking off.
      #
      # @param workspace [OpenStudio::Workspace] the workspace
      # @param object [OpenStudio::WorkspaceObject] the object just added
      # @param index [Integer] the field
      # @param name [String] the name to write
      # @return [void]
      # @raise [ArgumentError] when the name still is not kept
      def self.name_unresolved(workspace, object, index, name)
        level = workspace.strictnessLevel
        CheckedSetters.checked(workspace).setStrictnessLevel('None'.to_StrictnessLevel)
        CheckedSetters.checked(object).setString(index, name)
        CheckedSetters.checked(workspace).setStrictnessLevel(level)
        return if object.getString(index, false, true).to_s.casecmp?(name)

        raise ArgumentError, "#{object.iddObject.name} '#{object.nameString}' did not keep '#{name}' in field #{index}"
      end

      # Put a new object in the place of an old one: every object that names the old one by its type
      # and name (a branch, an equipment list, a terminal) names the new one.
      #
      # @param workspace [OpenStudio::Workspace] the workspace
      # @param old [OpenStudio::WorkspaceObject] the object to replace
      # @param type [String] the EnergyPlus type of the new object
      # @param fields [Array] its field values in order, its name first
      # @return [OpenStudio::WorkspaceObject] the new object
      def self.replace(workspace, old, type, fields)
        old_type = old.iddObject.name
        old_name = old.nameString
        places = []
        workspace.objects.each do |object|
          next if object.handle == old.handle

          (1...object.numFields).each do |index|
            next unless object.getString(index, false, true).to_s.casecmp?(old_name)
            next unless object.getString(index - 1, false, true).to_s.casecmp?(old_type)

            places << [object, index]
          end
        end
        old.remove
        new = add(workspace, type, fields)
        places.each do |object, index|
          CheckedSetters.checked(object).setString(index - 1, type)
          CheckedSetters.checked(object).setString(index, new.nameString)
        end
        # an actuator on the plant component names its type too
        workspace.getObjectsByType('EnergyManagementSystem:Actuator'.to_IddObjectType).each do |actuator|
          next unless actuator.getString(1).to_s.casecmp?(old_name) && actuator.getString(2).to_s.casecmp?("Plant Component #{old_type}")

          CheckedSetters.checked(actuator).setString(2, "Plant Component #{type}")
        end
        new
      end

      # ---------------------------------------------------------------------------------------
      # Steam
      # ---------------------------------------------------------------------------------------

      # Rewrites one hot water stand-in loop as a steam loop.
      class SteamLoop
        # @param model [OpenStudio::Model::Model] the model the workspace was translated from
        # @param workspace [OpenStudio::Workspace] the EnergyPlus workspace
        def initialize(model, workspace)
          @model = model
          @workspace = workspace
        end

        # Rewrite the loop: its fluid, its sizing, its setpoint, and every component on it.
        #
        # @param loop [OpenStudio::Model::PlantLoop] the stand-in loop
        # @param tag [Hash] its stand-in tag
        # @return [String] what was replaced
        # @raise [ArgumentError] when the loop is not in the workspace, or holds a component a steam
        #   loop cannot
        def convert(loop, tag)
          name = loop.nameString
          plant = EnergyPlusObjects.find(@workspace, 'PlantLoop', name)
          raise ArgumentError, "steam loop '#{name}' is not in the EnergyPlus input" if plant.nil?

          @steam_temp = tag['steam_temp_c'] || 100.0
          set(plant, 'Fluid Type', 'Steam')
          set(plant, 'Maximum Loop Temperature', (@steam_temp + 10.0).round(2))
          sizing = @workspace.getObjectsByType('Sizing:Plant'.to_IddObjectType).find { |object| object.getString(0).to_s.casecmp?(name) }
          unless sizing.nil?
            set(sizing, 'Loop Type', 'Steam')
            set(sizing, 'Design Loop Exit Temperature', @steam_temp.round(2))
            set(sizing, 'Loop Design Temperature Difference', tag['condensate_subcooling_k'] || 25.0)
          end
          hold_steam_temperature(name, EnergyPlusObjects.value(plant, 'Loop Temperature Setpoint Node Name'))

          counts = Hash.new(0)
          components(plant).each do |type, component_name|
            kind = STEAM_COMPONENTS[STEAM_COMPONENTS.keys.find { |key| key.casecmp?(type) }]
            if kind.nil?
              raise ArgumentError, "steam loop '#{name}' holds #{type} '#{component_name}', which has no steam form: " \
                                   "a steam loop takes #{STEAM_COMPONENTS.keys.join(', ')}"
            end
            old = EnergyPlusObjects.find(@workspace, type, component_name)
            new = send(kind, old)
            counts[new.iddObject.name] += 1
          end
          "steam loop '#{name}' at #{@steam_temp.round(1)} C: #{counts.sort.map { |type, count| "#{count} #{type}" }.join(', ')}"
        end

        private

        def set(object, field_name, value)
          index = EnergyPlusObjects.field_index(object.iddObject, field_name)
          raise ArgumentError, "#{object.iddObject.name} has no field '#{field_name}'" if index.nil?

          CheckedSetters.checked(object).setString(index, value.to_s)
          nil
        end

        def read(object, field_name, default = nil)
          EnergyPlusObjects.value(object, field_name) || default
        end

        # The [type, name] of every component on the loop's supply and demand branches.
        def components(plant)
          ['Plant Side Branch List Name', 'Demand Side Branch List Name'].flat_map do |field_name|
            list = EnergyPlusObjects.find(@workspace, 'BranchList', read(plant, field_name))
            (1...list.numFields).flat_map do |index|
              branch = EnergyPlusObjects.find(@workspace, 'Branch', list.getString(index).to_s)
              (2...branch.numFields).step(4).map { |start| [branch.getString(start).to_s, branch.getString(start + 1).to_s] }
            end
          end
        end

        # A steam loop is held at its steam temperature: one scheduled setpoint on its supply outlet.
        def hold_steam_temperature(loop_name, node)
          @workspace.objects.each do |object|
            next unless object.iddObject.name.start_with?('SetpointManager:')

            object.remove if read(object, 'Setpoint Node or NodeList Name').to_s.casecmp?(node.to_s)
          end
          schedule = EnergyPlusObjects.add(@workspace, 'Schedule:Constant', ["#{loop_name} Steam Temperature", nil, @steam_temp.round(2)])
          EnergyPlusObjects.add(@workspace, 'SetpointManager:Scheduled', ["#{loop_name} Steam Temperature Setpoint", 'Temperature', schedule.nameString, node])
        end

        def tag_of(old)
          object = @model.getModelObjectByName(old.nameString)
          (object.is_initialized && EnergyPlusObjects.stand_in(object.get)) || {}
        end

        def steam_pipe(old)
          EnergyPlusObjects.replace(@workspace, old, 'Pipe:Adiabatic:Steam',
                                    [old.nameString, read(old, 'Inlet Node Name'), read(old, 'Outlet Node Name')])
        end

        # A steam loop returns its condensate with a condensate pump, sized on the steam flow.
        def condensate_pump(old)
          coefficients = (1..4).map { |number| read(old, "Coefficient #{number} of the Part Load Performance Curve", [0, 1, 0, 0][number - 1]) }
          EnergyPlusObjects.replace(@workspace, old, 'Pump:VariableSpeed:Condensate',
                                    [old.nameString, read(old, 'Inlet Node Name'), read(old, 'Outlet Node Name'), 'Autosize',
                                     read(old, 'Design Pump Head'), 'Autosize', read(old, 'Motor Efficiency'),
                                     read(old, 'Fraction of Motor Inefficiencies to Fluid Stream'), *coefficients])
        end

        def steam_boiler(old)
          tag = tag_of(old)
          curve = tag['fuel_use_plr_coefficients'] || [1.0, 0.0, 0.0]
          EnergyPlusObjects.replace(@workspace, old, 'Boiler:Steam',
                                    [old.nameString, read(old, 'Fuel Type'), tag['max_operating_pressure_pa'] || DEFAULT_BOILER_PRESSURE_PA,
                                     read(old, 'Nominal Thermal Efficiency'), tag['design_outlet_steam_temp_c'] || (@steam_temp + 5.0).round(2),
                                     read(old, 'Nominal Capacity'), read(old, 'Minimum Part Load Ratio'), read(old, 'Maximum Part Load Ratio'),
                                     read(old, 'Optimum Part Load Ratio'), *curve, read(old, 'Boiler Water Inlet Node Name'),
                                     read(old, 'Boiler Water Outlet Node Name'), read(old, 'Sizing Factor'), read(old, 'End-Use Subcategory')])
        end

        def district_steam(old)
          EnergyPlusObjects.replace(@workspace, old, 'DistrictHeating:Steam',
                                    [old.nameString, read(old, 'Hot Water Inlet Node Name'), read(old, 'Hot Water Outlet Node Name'),
                                     read(old, 'Nominal Capacity'), read(old, 'Capacity Fraction Schedule Name')])
        end

        # A steam coil controls its own steam flow. On an air loop it holds the temperature its water
        # controller held, at the node that controller sensed; in a terminal or a zone unit it follows
        # the zone load.
        def steam_coil(old)
          tag = tag_of(old)
          subcooling = tag['subcooling_k'] || 5.0
          controller = @workspace.getObjectsByType('Controller:WaterCoil'.to_IddObjectType).find do |candidate|
            read(candidate, 'Actuator Node Name').to_s.casecmp?(read(old, 'Water Inlet Node Name').to_s)
          end
          setpoint_node = controller && read(controller, 'Sensor Node Name')
          remove_controller(controller) unless controller.nil?

          flow = 'Autosize'
          if read(old, 'Performance Input Method').to_s.casecmp?('NominalCapacity') && read(old, 'Rated Capacity').to_s =~ /\A[\d.eE+-]+\z/
            flow = read(old, 'Rated Capacity').to_f / (STEAM_DENSITY * (STEAM_LATENT_HEAT + (CONDENSATE_SPECIFIC_HEAT * subcooling)))
          end
          EnergyPlusObjects.replace(@workspace, old, 'Coil:Heating:Steam',
                                    [old.nameString, read(old, 'Availability Schedule Name'), flow, subcooling, tag['loop_subcooling_k'] || 20.0,
                                     read(old, 'Water Inlet Node Name'), read(old, 'Water Outlet Node Name'), read(old, 'Air Inlet Node Name'),
                                     read(old, 'Air Outlet Node Name'), setpoint_node ? 'TemperatureSetpointControl' : 'ZoneLoadControl', setpoint_node])
        end

        # Take a water coil controller out of its air loop's controller list, and the list out of the
        # air loop when the controller was its last.
        def remove_controller(controller)
          name = controller.nameString
          @workspace.getObjectsByType('AirLoopHVAC:ControllerList'.to_IddObjectType).each do |list|
            pairs = (1...list.numFields).step(2).map { |index| [list.getString(index).to_s, list.getString(index + 1).to_s] }
            next unless pairs.any? { |_, controller_name| controller_name.casecmp?(name) }

            kept = pairs.reject { |_, controller_name| controller_name.casecmp?(name) }
            list_name = list.nameString
            list.remove
            EnergyPlusObjects.add(@workspace, 'AirLoopHVAC:ControllerList', [list_name, *kept.flatten]) unless kept.empty?
          end
          controller.remove
        end

        # A steam radiator. With a radiant fraction, what does not fall on people is spread over the
        # surfaces of its zone by their area.
        def steam_baseboard(old)
          tag = tag_of(old)
          name = old.nameString
          radiant = tag['fraction_radiant'] || 0.0
          on_people = radiant.positive? ? (tag['fraction_radiant_on_people'] || 0.3) : nil
          design = EnergyPlusObjects.add(@workspace, 'ZoneHVAC:Baseboard:RadiantConvective:Steam:Design',
                                         ["#{name} Design", read(old, 'Heating Design Capacity Method'), read(old, 'Heating Design Capacity Per Floor Area'),
                                          read(old, 'Fraction of Autosized Heating Design Capacity'), read(old, 'Convergence Tolerance'), radiant, on_people])
          surfaces = radiant.positive? ? surface_fractions(name, 1.0 - on_people) : []
          EnergyPlusObjects.replace(@workspace, old, 'ZoneHVAC:Baseboard:RadiantConvective:Steam',
                                    [name, design.nameString, read(old, 'Availability Schedule Name'), read(old, 'Inlet Node Name'),
                                     read(old, 'Outlet Node Name'), read(old, 'Heating Design Capacity'), tag['subcooling_k'] || 5.0, 'Autosize',
                                     *surfaces.flatten])
        end

        # [surface name, fraction] for the surfaces of a zone unit's zone, the largest hundred, the
        # fractions in proportion to area and summing to +total+.
        def surface_fractions(unit_name, total)
          unit = @model.getZoneHVACComponentByName(unit_name)
          zone = unit.is_initialized ? unit.get.thermalZone : nil
          raise ArgumentError, "steam radiator '#{unit_name}' has a radiant fraction, and the model has no zone for it to radiate to" unless zone&.is_initialized

          surfaces = zone.get.spaces.flat_map(&:surfaces).sort_by { |surface| -surface.grossArea }.first(100)
          area = surfaces.sum(&:grossArea)
          surfaces.map { |surface| [surface.nameString, (total * surface.grossArea / area).round(6)] }
        end
      end

      # ---------------------------------------------------------------------------------------
      # Faults
      # ---------------------------------------------------------------------------------------

      # Add one fault object for a fault a model object carries.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @param workspace [OpenStudio::Workspace] the EnergyPlus workspace
      # @param object [OpenStudio::Model::ModelObject] the model object that carries the fault
      # @param fault [Hash] the fault, as {tag_fault} recorded it
      # @return [String] what was added
      # @raise [ArgumentError] for a fault type this does not know, or a target EnergyPlus's fault
      #   object does not take
      def self.add_fault(model, workspace, object, fault)
        type = fault['fault_type']
        definition = FAULT_TYPES[type]
        raise ArgumentError, "fault '#{fault['name']}': #{type} is not a fault type this writes (#{FAULT_TYPES.keys.join(', ')})" if definition.nil?

        idd_object = OpenStudio::IddFileAndFactoryWrapper.new('EnergyPlus'.to_IddFileType).getObject(type.to_IddObjectType).get
        target = fault_target(workspace, object, type, definition, idd_object)
        fields = (0...idd_object.numFields).map do |index|
          field_name = idd_object.getField(index).get.name
          if field_name == 'Name' then fault['name']
          elsif field_name.end_with?('Object Type') then target.iddObject.name
          elsif field_name.end_with?('Object Name') || TARGET_NAME_FIELDS.include?(field_name) then target.nameString
          elsif field_name == 'Water Coil Controller Name' then water_coil_controller(workspace, target)
          else (fault['fields'] || {})[field_name]
          end
        end
        fields.pop while fields.last.nil?
        add(workspace, type, fields)
        "fault #{fault['fault_id'] || '(no fault_id)'}: #{type} '#{fault['name']}' on #{target.iddObject.name} '#{target.nameString}'"
      end

      # The workspace object a fault object names: the one translated from the model object that
      # carries the fault, of a type the fault takes.
      #
      # @return [OpenStudio::WorkspaceObject] the target
      # @raise [ArgumentError] when the workspace has no such object
      def self.fault_target(workspace, object, type, definition, idd_object)
        allowed = definition[:types]
        if allowed.nil?
          type_field = (0...idd_object.numFields).map { |index| idd_object.getField(index).get }.find { |field| field.name.end_with?('Object Type') }
          allowed = type_field.keys.map(&:name)
        end
        name = object.nameString
        candidates = workspace.objects.select { |candidate| allowed.any? { |allowed_type| allowed_type.casecmp?(candidate.iddObject.name) } }
        target = if definition[:target] == :zone
                   candidates.find { |candidate| value(candidate, 'Zone or ZoneList Name').to_s.casecmp?(name) || value(candidate, 'Zone Name').to_s.casecmp?(name) }
                 else
                   candidates.find { |candidate| candidate.nameString.casecmp?(name) }
                 end
        return target unless target.nil?

        found = workspace.getObjectsByName(name).map { |candidate| candidate.iddObject.name }
        is_now = found.empty? ? 'is not in the EnergyPlus input' : "is a #{found.join(' and a ')} in the EnergyPlus input"
        of_zone = definition[:target] == :zone ? "a #{allowed.join(' or ')} of zone " : ''
        raise ArgumentError, "#{type}: #{of_zone}'#{name}' #{is_now}, and the fault takes #{allowed.join(', ')}"
      end

      # The water coil controller of a coil, for a fault on the sensor it controls to.
      #
      # @return [String, nil] the controller's name, nil for a coil with none
      def self.water_coil_controller(workspace, coil)
        inlet = value(coil, 'Water Inlet Node Name')
        return nil if inlet.nil?

        controller = workspace.getObjectsByType('Controller:WaterCoil'.to_IddObjectType).find { |candidate| value(candidate, 'Actuator Node Name').to_s.casecmp?(inlet) }
        controller&.nameString
      end
    end
  end
end
