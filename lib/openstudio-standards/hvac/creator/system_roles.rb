module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:SystemRoles

    # What an air loop is in the building: a dedicated outdoor air system, a packaged single zone
    # unit, a central variable air volume system. A retrofit picks its systems by role, where a name
    # says it only by convention.
    #
    # The role is the one the loop was built with, when its spec states one (+role+), and is otherwise
    # read from how the loop is built. See {SystemRoles::AIR_LOOP_ROLES}.
    #
    # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
    # @return [String] one of {SystemRoles::AIR_LOOP_ROLES}
    def self.air_loop_role(air_loop)
      SystemRoles.stated(air_loop) || SystemRoles.infer_air_loop(air_loop)
    end

    # What a plant loop is in the building: the hot water loop, the condenser water loop. The role is
    # the one the loop was built with, when its spec states one (+role+), and is otherwise read from
    # the loop's type and what is on it. See {SystemRoles::PLANT_LOOP_ROLES}.
    #
    # @param plant_loop [OpenStudio::Model::PlantLoop] the plant loop
    # @return [String, nil] one of {SystemRoles::PLANT_LOOP_ROLES}; nil for a loop with no equipment
    #   or type to tell it by
    def self.plant_loop_role(plant_loop)
      SystemRoles.stated(plant_loop) || SystemRoles.infer_plant_loop(plant_loop)
    end

    # The roles of the components and systems a retrofit selects by, and how each is told.
    module SystemRoles
      extend CheckedSetters

      # The additional property of a loop that holds the role its spec states.
      FEATURE = 'hvac_role'.freeze

      # The roles of an air loop, with how one that states none is told. The first that fits is taken:
      #
      # - +evaporative_cooler+: cools with direct evaporation alone
      # - +recirculating+: no outdoor air system (a residential split system, a computer room unit)
      # - +doas+: a dedicated outdoor air system: sized on the ventilation requirement, or all outdoor
      #   air beside other equipment that conditions its zones
      # - +dual_duct+
      # - +single_zone_packaged+, +single_zone_central+: serves one zone; central is chilled water cooled
      # - +multizone_packaged_vav+, +multizone_central_vav+: with variable air volume terminals
      # - +multizone_constant_volume+
      AIR_LOOP_ROLES = %w[doas single_zone_packaged single_zone_central multizone_packaged_vav multizone_central_vav
                          multizone_constant_volume dual_duct recirculating evaporative_cooler].freeze

      # The roles of a plant loop. +heat_pump+ is the loop of water source heat pumps, +ground+ the
      # loop of a ground heat exchanger. +intermediate+ is only ever stated: a loop between a source and
      # the loop that distributes its heat, which would else pass for another hot or chilled water loop.
      PLANT_LOOP_ROLES = %w[hot_water chilled_water condenser_water heat_pump ground service_water_heating steam intermediate].freeze

      # The roles of a component: groups of the OpenStudio classes that do the same thing.
      # +supplemental_heating_coil+ is not a class but a place, that of a unit's second heating coil;
      # +heating_coil+ is any other. +zone_equipment+ is what a zone's equipment list holds apart from
      # its air terminals and exhaust fans.
      COMPONENT_ROLES = {
        'boiler' => /\ABoiler/,
        'chiller' => /\AChiller/,
        'plant_heat_pump' => /\A(?:HeatPump(?:PlantLoop|WaterToWater|AirToWater)|CentralHeatPumpSystem|PlantComponentUserDefined)/,
        'district_heating' => /\ADistrictHeating/,
        'district_cooling' => /\ADistrictCooling/,
        'heat_rejection' => /\A(?:CoolingTower|FluidCooler|EvaporativeFluidCooler)/,
        'ground_heat_exchanger' => /\AGroundHeatExchanger/,
        'fluid_heat_exchanger' => /\AHeatExchangerFluidToFluid/,
        'thermal_storage' => /\AThermalStorage/,
        'pump' => /\A(?:Pump|HeaderedPumps)/,
        'fan' => /\AFan(?!ZoneExhaust)/,
        'exhaust_fan' => /\AFanZoneExhaust/,
        'heating_coil' => /\ACoil(?:System)?Heating/,
        'supplemental_heating_coil' => /\ACoilHeating/,
        'cooling_coil' => /\ACoil(?:System)?Cooling/,
        'unitary_system' => /\AAirLoopHVACUnitary/,
        'energy_recovery' => /\AHeatExchangerAirToAir/,
        'evaporative_cooler' => /\AEvaporativeCooler/,
        'humidifier' => /\AHumidifier/,
        'air_terminal' => /\AAirTerminal/,
        'zone_equipment' => /\A(?:ZoneHVAC|WaterHeaterHeatPump)/
      }.freeze

      # The supply air temperature (C) in heating above which an air loop heats its zones, and does not
      # only bring them tempered outdoor air.
      HEATS_THE_ZONE_ABOVE = 32.0

      # Record the role a spec states for a loop.
      #
      # @param loop [OpenStudio::Model::Loop] the loop
      # @param spec [Hash] the loop's spec
      # @param roles [Array<String>] the roles a loop of its kind can have
      # @return [void]
      # @raise [ArgumentError] on a role that is not one
      def self.record(loop, spec, roles)
        role = spec[:role]
        return if role.nil?
        raise ArgumentError, "role '#{role}' is not one of #{roles.join(', ')}" unless roles.include?(role)

        checked(loop.additionalProperties, 'role').setFeature(FEATURE, role)
        nil
      end

      # @param loop [OpenStudio::Model::Loop] the loop
      # @return [String, nil] the role the loop was built with
      def self.stated(loop)
        # asking an object for its additional properties makes them, so look first
        return nil unless loop.hasAdditionalProperties

        role = loop.additionalProperties.getFeatureAsString(FEATURE)
        role.is_initialized ? role.get : nil
      end

      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @return [String] the role its equipment gives it
      def self.infer_air_loop(air_loop)
        types = supply_types(air_loop)
        coils = types.grep(COMPONENT_ROLES['cooling_coil'])
        evaporative = types.any? { |type| type.start_with?('EvaporativeCoolerDirect') }
        return 'evaporative_cooler' if evaporative && (coils.empty? || coils_never_run?(air_loop))
        return 'recirculating' if air_loop.airLoopHVACOutdoorAirSystem.empty?
        return 'doas' if dedicated_outdoor_air?(air_loop)
        return 'dual_duct' if air_loop.isDualDuct

        central = coils.any? { |type| type.start_with?('CoilCoolingWater', 'CoilSystemCoolingWater') && !type.include?('ToAirHeatPump') }
        return "single_zone_#{central ? 'central' : 'packaged'}" if air_loop.thermalZones.size == 1
        return "multizone_#{central ? 'central' : 'packaged'}_vav" if HVAC.air_loop_hvac_vav_system?(air_loop) || variable_terminals?(air_loop)

        'multizone_constant_volume'
      end

      # @param plant_loop [OpenStudio::Model::PlantLoop] the plant loop
      # @return [String, nil] the role its type and equipment give it
      def self.infer_plant_loop(plant_loop)
        return 'steam' if plant_loop.fluidType == 'Steam'
        return 'service_water_heating' if HVAC.plant_loop_swh_loop?(plant_loop)

        supply = plant_loop.supplyComponents.map { |component| type(component) }
        return 'ground' if supply.any? { |name| name.start_with?('GroundHeatExchanger', 'PlantComponentTemperatureSource') }
        return 'heat_pump' if plant_loop.demandComponents.any? { |component| type(component).match?(/\ACoil(?:Cooling|Heating)WaterToAirHeatPump/) }

        { 'Heating' => 'hot_water', 'Cooling' => 'chilled_water', 'Condenser' => 'condenser_water', 'Steam' => 'steam' }[plant_loop.sizingPlant.loopType]
      end

      # Whether a component has a role.
      #
      # @param component [OpenStudio::Model::ModelObject] the component
      # @param role [String] one of {COMPONENT_ROLES}
      # @return [Boolean]
      def self.component?(component, role)
        return false unless type(component).match?(COMPONENT_ROLES.fetch(role))
        return true unless %w[heating_coil supplemental_heating_coil].include?(role)

        supplemental?(component) == (role == 'supplemental_heating_coil')
      end

      # The types whose EnergyPlus name is longer than, or another than, that of the class.
      TYPE_NAMES = { 'LowTemperatureRadiantVariableFlow' => 'LowTempRadiantVarFlow',
                     'LowTemperatureRadiantConstantFlow' => 'LowTempRadiantConstFlow',
                     'ConstantVolumeCooledBeam' => 'ConstantVolumeChilledBeam' }.freeze

      # The type of an object as a spec gives it: its +obj_type+ or +air_terminal_type+.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [String] e.g. 'CoilHeatingWater'
      def self.type(object)
        name = object.iddObjectType.valueName.delete_prefix('OS_').delete('_')
        TYPE_NAMES.each { |long, short| name = name.sub(long, short) }
        name
      end

      # The unit a component is part of: the packaged unit of a coil, the terminal of a reheat coil.
      #
      # @param component [OpenStudio::Model::ModelObject] the component
      # @return [OpenStudio::Model::ModelObject, nil] the unit, or nil for a component that stands alone
      def self.container(component)
        hvac = component.to_HVACComponent
        return nil if hvac.empty?

        in_zone_unit = hvac.get.containingZoneHVACComponent
        return in_zone_unit.get if in_zone_unit.is_initialized

        in_unit = hvac.get.containingHVACComponent
        in_unit.is_initialized ? in_unit.get : nil
      end

      # Whether a component is the second heating coil of the unit it is in.
      def self.supplemental?(component)
        unit = container(component)
        return false if unit.nil?

        unit = concrete(unit)
        return false unless unit.respond_to?(:supplementalHeatingCoil)

        coil = unit.supplementalHeatingCoil
        coil = coil.is_initialized ? coil.get : nil if coil.respond_to?(:is_initialized)
        !coil.nil? && coil.handle == component.handle
      end
      private_class_method :supplemental?

      # An object as its own class. OpenStudio hands many objects over as a base class, which has none
      # of the methods the object is read or changed by.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @return [OpenStudio::Model::ModelObject] the same object
      def self.concrete(object)
        cast = "to_#{type(object).sub('ChilledBeam', 'CooledBeam')}"
        return object unless object.respond_to?(cast)

        own = object.public_send(cast)
        own.is_initialized ? own.get : object
      end

      # What is on the supply side of an air loop, with the parts of its unitary systems.
      def self.supply_parts(air_loop)
        air_loop.supplyComponents.flat_map do |component|
          [component, *(component.to_ParentObject.is_initialized ? component.to_ParentObject.get.children : [])]
        end
      end
      private_class_method :supply_parts

      # The node at the outlet of a component, on its air side where it has one.
      #
      # @param component [OpenStudio::Model::ModelObject] a component on a loop
      # @return [OpenStudio::Model::Node] the node
      # @raise [ArgumentError] when the component is not connected
      def self.air_outlet_node(component)
        node_of(component, %i[airOutletModelObject supplyOutletModelObject primaryAirOutletModelObject outletModelObject])
      end

      # The node at a port of a component.
      #
      # @param component [OpenStudio::Model::ModelObject] a component on a loop
      # @param readers [Array<Symbol>] the methods to read the port with, of which the first the component has is used
      # @return [OpenStudio::Model::Node] the node
      # @raise [ArgumentError] when the component is not connected
      def self.node_of(component, readers)
        component = concrete(component)
        readers.each do |reader|
          next unless component.respond_to?(reader)

          object = component.public_send(reader)
          return object.get.to_Node.get if object.is_initialized && object.get.to_Node.is_initialized
        end
        raise ArgumentError, "'#{component.nameString}' (#{type(component)}) is not connected, so there is no node at its inlet or outlet"
      end

      # @return [Array<String>] the types of them
      def self.supply_types(air_loop)
        supply_parts(air_loop).map { |object| type(object) }
      end
      private_class_method :supply_types

      # Whether an air loop only brings its zones their outdoor air.
      def self.dedicated_outdoor_air?(air_loop)
        sizing = air_loop.sizingSystem
        return true if sizing.typeofLoadtoSizeOn == 'VentilationRequirement'
        return false unless sizing.allOutdoorAirinCooling && sizing.allOutdoorAirinHeating
        # a furnace beside window air conditioners has those flags too, and heats its zone with hot air
        return false if sizing.centralHeatingDesignSupplyAirTemperature > HEATS_THE_ZONE_ABOVE

        zones = air_loop.thermalZones
        !zones.empty? && zones.all? do |zone|
          zone.airLoopHVACs.size > 1 || zone.equipment.any? { |equipment| type(equipment).start_with?('ZoneHVAC') }
        end
      end
      private_class_method :dedicated_outdoor_air?

      # Whether every cooling coil of an air loop is scheduled off. The unitary system that cycles the
      # fan of an evaporative cooler has to have a cooling coil, so it has one that never runs.
      def self.coils_never_run?(air_loop)
        supply_parts(air_loop).select { |part| type(part).match?(COMPONENT_ROLES['cooling_coil']) }.all? do |coil|
          coil = concrete(coil)
          next false unless coil.respond_to?(:availabilitySchedule)

          schedule = coil.availabilitySchedule
          schedule = schedule.is_initialized ? schedule.get : nil if schedule.respond_to?(:is_initialized)
          limits = schedule && OpenstudioStandards::Schedules.schedule_get_min_max(schedule)
          !limits.nil? && limits['max'] == 0
        end
      end
      private_class_method :coils_never_run?

      def self.variable_terminals?(air_loop)
        air_loop.demandComponents.any? { |component| type(component).match?(/\AAirTerminalSingleDuct(?:VAV|ParallelPIU|SeriesPIU)/) }
      end
      private_class_method :variable_terminals?
    end
  end
end
