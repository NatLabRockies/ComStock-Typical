module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:PlantLoopBuilder
    # Builds a PlantLoop from a creator spec.
    #
    # This is the system layer: it calls the component factory to build each component
    # disconnected, then owns all connection — placing components on the supply inlet, parallel
    # branches, and supply outlet, connecting demand-side equipment, and placing the loop setpoint
    # managers. See the two-layer architecture in the implementation plan.
    module PlantLoopBuilder
      extend CheckedSetters

      # Build a plant loop and connect its components.
      #
      # @param spec [Hash] a plantLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::PlantLoop] the connected loop
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        return build_existing(spec, context) if spec[:existing]
        return SteamLoopBuilder.build(spec, context) if SteamLoopBuilder.steam?(spec)

        loop = OpenStudio::Model::PlantLoop.new(context.model)
        context.name_object(loop, spec[:name], system: true) if spec[:name]
        Metadata.record(loop, spec)
        SystemRoles.record(loop, spec, SystemRoles::PLANT_LOOP_ROLES)

        apply_sizing(loop, spec[:design_info] || {})
        apply_loop_settings(loop, spec)
        apply_availability(loop, spec[:availability], context) if spec[:availability]

        # Loop-level setpoint managers go on before the equipment, as the legacy creators do: a
        # component may read the loop's setpoint at build time (the central air-source heat pump's
        # EMS sensor takes its key from the supply outlet node's scheduled manager, and silently
        # gets an empty key — an EnergyPlus fatal — if no manager is there yet). Managers that name
        # an spm_node wait until that component exists.
        loop_controls, node_controls = (spec[:controls] || []).partition { |spm_spec| spm_spec[:spm_node].nil? }
        place_controls(loop, loop_controls, context)

        place_series_on_node(build_all(spec[:supply_inlet_components], context), loop.supplyInletNode)
        (spec[:supply_branches] || []).each { |branch| place_branch(loop, build_all(branch, context)) }
        place_series_on_node(build_all(spec[:supply_outlet_components], context), loop.supplyOutletNode)
        build_all(spec[:demand_components], context).each { |component| checked(loop).addDemandBranchForComponent(component) }
        place_series_on_node(build_all(spec[:demand_inlet_components], context), loop.demandInletNode)

        # Most loops carry the conventional adiabatic bypass and outlet pipes; a loop may opt out.
        add_loop_pipes(loop, context, spec[:supply_bypass_name], spec[:demand_bypass_name]) unless spec[:loop_pipes] == false
        place_controls(loop, node_controls, context)
        OperationSchemes.apply(loop, spec[:operation_schemes], context)
        apply_design_wet_bulb_sizing(loop, spec, context) if (spec[:design_info] || {})[:size_for_design_wet_bulb]
        apply_ground_hx(loop, spec, context) if spec[:ground_hx_loop]

        context.register_plant_loop(loop.name.get, loop)
        build_secondary_loop(loop, spec[:secondary_loop], context) if spec[:secondary_loop]
        loop
      end

      # Change a plant loop the model holds already, found by its name: its design temperatures, its
      # fluid and temperature limits, and its setpoint managers, which take the place of the ones it
      # has. The passes that run after the zones ({PostSteps}) take such an entry as they take any
      # other. No equipment is added, and a key that would is left unread, so the build reports it.
      #
      # @param spec [Hash] a plantLoop spec with +existing: true+
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::PlantLoop, Array] the loop, or those the entry selects
      def self.build_existing(spec, context)
        return RetrofitBuilder.each_selected(spec, 'plant_loop', context) { |loop, copy| change(loop, copy, context) } if spec[:select]

        change(context.plant_loop(spec[:name]), spec, context)
      end

      # Change a plant loop of the model as an entry with +existing: true+ says (see {build_existing}).
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param spec [Hash] the entry
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::PlantLoop] the loop
      def self.change(loop, spec, context)
        Metadata.record(loop, spec)
        SystemRoles.record(loop, spec, SystemRoles::PLANT_LOOP_ROLES)
        apply_sizing(loop, spec[:design_info]) if spec[:design_info]
        autosize_flows(loop) if spec[:autosize_flows]
        apply_loop_settings(loop, spec)
        replace_controls(loop, spec[:controls], context) if spec[:controls]
        context.register_plant_loop(loop.name.get, loop)
        loop
      end

      # Autosize what depends on the temperatures of a loop: its flow, the flow of its pumps, and the
      # coils it serves, with the water flow of the terminal or zone unit each is in. The capacity of
      # what heats or cools the loop is left alone.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @return [void]
      def self.autosize_flows(loop)
        loop.autosizeMaximumLoopFlowRate
        # the water in the loop follows from its flow
        loop.autocalculatePlantLoopVolume
        (loop.supplyComponents.to_a + loop.demandComponents.to_a).each do |component|
          type = SystemRoles.type(component)
          component.to_HVACComponent.get.autosize if type.start_with?('Pump', 'HeaderedPumps') || type.match?(/\ACoil(?:Cooling|Heating)(?!WaterToAirHeatPump)/)
          next unless type.start_with?('Coil')

          unit = SystemRoles.container(component)
          next if unit.nil?

          unit = SystemRoles.concrete(unit)
          flow = type.start_with?('CoilHeating') ? /\AautosizeMaximumHotWater(?:[Oo]rSteam)?FlowRate\z/ : /\AautosizeMaximumColdWaterFlowRate\z/
          unit.methods.grep(flow).each { |autosize| unit.public_send(autosize) }
        end
        nil
      end

      # Put setpoint managers on the nodes of a loop in place of the ones there. The old ones go
      # first, so that a new one can have the name of the one it replaces.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param specs [Array<Hash>] the controls specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.replace_controls(loop, specs, context)
        nodes = specs.map { |spec| SetpointManagerFactory.target_node(spec[:spm_node], loop, loop.supplyOutletNode, context) }
        nodes.uniq(&:handle).flat_map { |node| node.setpointManagers.to_a }.each(&:remove)
        place_controls(loop, specs, context)
      end

      # Apply SizingPlant fields from the design_info.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param design [Hash] the design_info spec
      # @return [void]
      def self.apply_sizing(loop, design)
        sizing = loop.sizingPlant
        checked(sizing).setLoopType(design[:loop_type]) if design[:loop_type]
        exit_temp = Quantities.resolve(design, 'supply_temp', :temperature)
        checked(sizing).setDesignLoopExitTemperature(exit_temp) unless exit_temp.nil?
        delta = Quantities.resolve(design, 'temp_delta', :temperature_difference)
        checked(sizing).setLoopDesignTemperatureDifference(delta) unless delta.nil?
        checked(sizing).setSizingOption(design[:sizing_option]) if design[:sizing_option]
        checked(sizing).setZoneTimestepsinAveragingWindow(design[:averaging_window]) if design[:averaging_window]
        checked(sizing).setCoincidentSizingFactorMode(design[:coincident_sizing_factor_mode]) if design[:coincident_sizing_factor_mode]
        nil
      end

      # Size a condenser loop and its towers for the design wet bulb of the model's weather, by the
      # approach temperature of 90.1-2010 G3.1.3.11, and give it the setpoint manager that goes with
      # it. That settles the values a spec could otherwise state, so one that states them is refused.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop, with its towers
      # @param spec [Hash] the plantLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] for a loop that is not a condenser loop, or a spec that states a value
      #   this sets
      def self.apply_design_wet_bulb_sizing(loop, spec, context)
        design = spec[:design_info]
        raise ArgumentError, "plant loop '#{loop.name}': size_for_design_wet_bulb is for a Condenser loop, not a #{design[:loop_type]} one" unless design[:loop_type] == 'Condenser'

        stated = design.keys.select { |key| key.to_s.match?(/\A(?:supply_temp|temp_delta)_/) }.map { |key| "design_info.#{key}" }
        stated << 'controls' unless (spec[:controls] || []).empty?
        (spec[:supply_branches] || []).flatten.each do |component|
          stated += component.keys.select { |key| key.to_s.match?(/\Adesign_(?:range|approach)_temp_/) }.map { |key| "#{component[:name]} #{key}" }
        end
        unless stated.empty?
          raise ArgumentError, "plant loop '#{loop.name}': size_for_design_wet_bulb sets the design temperatures and the setpoint manager, " \
                               "so the spec cannot also state #{stated.join(', ')}"
        end

        HVAC.apply_90_1_condenser_water_sizing(context.model, loop)
        nil
      end

      # Apply fluid, load distribution, and temperature-limit fields to the loop.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param spec [Hash] the plantLoop spec
      # @return [void]
      def self.apply_loop_settings(loop, spec)
        checked(loop).setFluidType(spec[:fluid_type]) if spec[:fluid_type]
        checked(loop).setGlycolConcentration((spec[:glycol_percent] * 100).round) if spec[:glycol_percent]
        checked(loop).setLoadDistributionScheme(spec[:load_distribution_scheme]) if spec[:load_distribution_scheme]
        checked(loop).setCommonPipeSimulation(spec[:common_pipe_sim]) if spec[:common_pipe_sim]
        min_temp = Quantities.resolve(spec, 'min_loop_temp', :temperature)
        checked(loop).setMinimumLoopTemperature(min_temp) unless min_temp.nil?
        max_temp = Quantities.resolve(spec, 'max_loop_temp', :temperature)
        checked(loop).setMaximumLoopTemperature(max_temp) unless max_temp.nil?
        max_flow = Quantities.resolve(spec, 'max_loop_flow', :water_flow)
        checked(loop).setMaximumLoopFlowRate(max_flow) unless max_flow.nil?
        # Additional properties are how downstream standards code recognizes a loop's role, so they
        # are part of the loop's declared identity rather than a side note.
        (spec[:additional_properties] || {}).each do |key, value|
          checked(loop.additionalProperties).setFeature(key.to_s, value)
        end
        nil
      end

      # Apply the loop's availability: its outdoor air temperature limits and its schedule, each an
      # availability manager on the loop. The loop is off at or above max_oat and at or below
      # min_oat, and follows the schedule between them.
      #
      # EnergyPlus gives a plant loop the status of the first of its availability managers that has
      # one. A temperature limit has none while the outdoor air is inside it, and a scheduled
      # manager always has one, so the limits go before the schedule (see
      # {order_availability_managers}).
      #
      # Night cycling is an air-loop control, so a night_cycle given here is reported rather than
      # dropped.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param availability [Hash] the availability spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when min_oat is not below max_oat, which leaves the loop always off
      def self.apply_availability(loop, availability, context)
        max_oat = Quantities.resolve(availability, 'max_oat', :temperature)
        min_oat = Quantities.resolve(availability, 'min_oat', :temperature)
        if max_oat && min_oat && min_oat >= max_oat
          raise ArgumentError, "plant loop '#{loop.name}': availability.min_oat (#{min_oat.round(1)} C) is not below max_oat " \
                               "(#{max_oat.round(1)} C), so the loop would be off at every outdoor air temperature"
        end

        add_outdoor_air_limit(loop, OpenStudio::Model::AvailabilityManagerHighTemperatureTurnOff, 'High', max_oat, :max_oat, context)
        add_outdoor_air_limit(loop, OpenStudio::Model::AvailabilityManagerLowTemperatureTurnOff, 'Low', min_oat, :min_oat, context)
        if availability[:schedule_name]
          manager = OpenStudio::Model::AvailabilityManagerScheduled.new(context.model)
          manager.setName("#{loop.name} Availability Manager")
          checked(manager).setSchedule(context.schedule(availability[:schedule_name]))
          checked(loop).addAvailabilityManager(manager)
        end
        order_availability_managers(loop)
        context.warn("plant loop '#{loop.name}': availability.night_cycle applies to air loops only and is ignored") if availability[:night_cycle]
        nil
      end

      # Add an availability manager that turns the loop off beyond an outdoor air temperature.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param manager_class [Class] the high or the low temperature turn off manager
      # @param side [String] 'High' or 'Low', for the manager's name
      # @param limit_c [Float, nil] the outdoor air dry-bulb temperature (C); nil adds nothing
      # @param key [Symbol] the spec key the limit came from
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.add_outdoor_air_limit(loop, manager_class, side, limit_c, key, context)
        return if limit_c.nil?

        manager = manager_class.new(context.model)
        manager.setName("#{loop.name} #{side} Outdoor Temperature Lockout")
        checked(manager, key).setSensorNode(context.model.outdoorAirNode)
        checked(manager, key).setTemperature(limit_c)
        checked(loop).addAvailabilityManager(manager)
        nil
      end

      # Put a plant loop's availability managers in the order in which each one takes effect.
      #
      # EnergyPlus runs a plant loop's managers in list order, and the first that gives a status sets
      # the loop's (air loops differ: there an off status from any manager wins). A scheduled manager
      # gives one at every time step, on or off, so a manager listed after it is never asked. The
      # scheduled manager therefore goes last, and a loop can follow only one of them.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @return [void]
      # @raise [ArgumentError] when the loop has more than one scheduled manager
      def self.order_availability_managers(loop)
        managers = loop.availabilityManagers
        scheduled, others = managers.partition { |manager| manager.to_AvailabilityManagerScheduled.is_initialized }
        if scheduled.size > 1
          raise ArgumentError, "plant loop '#{loop.name}' has #{scheduled.size} scheduled availability managers " \
                               "(#{scheduled.map { |manager| "'#{manager.name}'" }.join(', ')}): each decides at every time step, so EnergyPlus " \
                               'would follow the first and never ask the others'
        end

        ordered = others + scheduled
        checked(loop).setAvailabilityManagers(ordered) unless ordered.map(&:handle) == managers.map(&:handle)
        nil
      end

      # Add the standard adiabatic bypass and connecting pipes a plant loop needs: a supply-equipment
      # bypass branch, a demand (coil) bypass branch, and supply-outlet, demand-inlet, and
      # demand-outlet pipes. Names follow the loop name so a built loop matches the conventional
      # topology.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param supply_bypass_name [String, nil] name for the supply-equipment bypass pipe
      # @param demand_bypass_name [String, nil] name for the demand (coil) bypass pipe
      # @return [void]
      def self.add_loop_pipes(loop, context, supply_bypass_name = nil, demand_bypass_name = nil)
        name = loop.name.get

        supply_bypass = OpenStudio::Model::PipeAdiabatic.new(context.model)
        supply_bypass.setName(supply_bypass_name || "#{name} Supply Equipment Bypass")
        checked(loop).addSupplyBranchForComponent(supply_bypass)

        coil_bypass = OpenStudio::Model::PipeAdiabatic.new(context.model)
        coil_bypass.setName(demand_bypass_name || "#{name} Coil Bypass")
        checked(loop).addDemandBranchForComponent(coil_bypass)

        supply_outlet = OpenStudio::Model::PipeAdiabatic.new(context.model)
        supply_outlet.setName("#{name} Supply Outlet")
        checked(supply_outlet).addToNode(loop.supplyOutletNode)

        demand_inlet = OpenStudio::Model::PipeAdiabatic.new(context.model)
        demand_inlet.setName("#{name} Demand Inlet")
        checked(demand_inlet).addToNode(loop.demandInletNode)

        demand_outlet = OpenStudio::Model::PipeAdiabatic.new(context.model)
        demand_outlet.setName("#{name} Demand Outlet")
        checked(demand_outlet).addToNode(loop.demandOutletNode)
        nil
      end

      # Build every component in a list via the component factory.
      #
      # @param specs [Array<Hash>, nil] component specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param steam_loop [Boolean] the components are those of a steam loop (see SteamLoopBuilder)
      # @return [Array<OpenStudio::Model::ModelObject>] the built components
      def self.build_all(specs, context, steam_loop: false)
        (specs || []).map { |component_spec| ComponentFactory.build(component_spec, context, steam_loop: steam_loop) }
      end

      # Place components in series starting at a node.
      #
      # @param components [Array<OpenStudio::Model::ModelObject>] the components, in flow order
      # @param node [OpenStudio::Model::Node] the starting node
      # @return [void]
      def self.place_series_on_node(components, node)
        return if components.empty?

        keeping_fluid(node.plantLoop.get) do
          checked(components.first).addToNode(node)
          components.each_cons(2) do |upstream, downstream|
            checked(downstream).addToNode(upstream.outletModelObject.get.to_Node.get)
          end
        end
        nil
      end

      # Place a parallel supply branch, with its components in series along the branch.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param components [Array<OpenStudio::Model::ModelObject>] the branch components, in flow order
      # @return [void]
      def self.place_branch(loop, components)
        return if components.empty?
        # a self-placing component (e.g. AirSourceHeatPump) already added itself to the loop
        return if components.size == 1 && already_on_plant_loop?(components.first)

        keeping_fluid(loop) do
          checked(loop).addSupplyBranchForComponent(components.first)
          components.each_cons(2) do |upstream, downstream|
            checked(downstream).addToNode(upstream.outletModelObject.get.to_Node.get)
          end
        end
        nil
      end

      # Put components on a loop and leave it the fluid it has. OpenStudio makes the fluid of a loop water when a
      # vertical ground heat exchanger or a hot water boiler is put on its supply side.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @yield puts the components on it
      # @return [void]
      def self.keeping_fluid(loop)
        fluid = loop.fluidType
        glycol = loop.glycolConcentration
        yield
        return if loop.fluidType == fluid && loop.glycolConcentration == glycol

        checked(loop, 'fluid_type', stated: false).setFluidType(fluid)
        checked(loop, 'glycol_percent', stated: false).setGlycolConcentration(glycol)
        nil
      end

      # Whether a component has already been connected to a plant loop (it self-placed).
      #
      # @param component [OpenStudio::Model::ModelObject] the component
      # @return [Boolean] true when the component is already on a plant loop
      def self.already_on_plant_loop?(component)
        component.respond_to?(:plantLoop) && component.plantLoop.is_initialized
      end

      # Build and place the loop setpoint managers. The default node is the supply outlet; a
      # +spm_node+ override targets a named supply component's outlet (see {SetpointManagerFactory.place}).
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param specs [Array<Hash>] the controls specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_controls(loop, specs, context)
        specs.each do |spm_spec|
          manager = SetpointManagerFactory.build(spm_spec, context)
          SetpointManagerFactory.place(manager, spm_spec, loop, loop.supplyOutletNode, context)
        end
        nil
      end

      # Drive a loop's temperature-source component from its inlet temperature using EMS, so the
      # loop mimics a ground heat exchanger. The source outlet temperature follows a linear reset
      # off the loop inlet temperature (Tout = slope * Tin + intercept); the slope and intercept are
      # derived from a control-temperature envelope, all of which +ems_params+ may override.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param spec [Hash] the plantLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply_ground_hx(loop, spec, context)
        source = loop.supplyComponents.map { |c| c.to_PlantComponentTemperatureSource }.find(&:is_initialized)
        if source.nil?
          context.warn("ground_hx_loop '#{loop.name.get}' has no PlantComponentTemperatureSource; skipping the ground heat exchanger EMS")
          return
        end
        source = source.get

        slope, intercept = ground_hx_reset(spec[:ems_params] || {})
        schedule = ground_hx_source_schedule(source, context.model)
        install_ground_hx_ems(loop, source, schedule, slope, intercept, context)
        nil
      end

      # Resolve the linear reset (slope, intercept) for the ground heat exchanger outlet
      # temperature from the ems_params control-temperature envelope, with typical defaults.
      #
      # @param params [Hash] the ems_params spec
      # @return [Array(Float, Float)] the slope (C per C) and intercept (C)
      def self.ground_hx_reset(params)
        return [params[:slope].to_f, params[:intercept].to_f] if params[:slope] && params[:intercept]

        min_inlet = Quantities.resolve(params, 'min_inlet_temp', :temperature) || 10.0
        max_inlet = Quantities.resolve(params, 'max_inlet_temp', :temperature) || 35.0
        min_outlet = Quantities.resolve(params, 'min_outlet_temp', :temperature) || 10.0
        max_outlet = Quantities.resolve(params, 'max_outlet_temp', :temperature) || 24.0
        slope = (max_outlet - min_outlet) / (max_inlet - min_inlet)
        [slope, min_outlet - (slope * min_inlet)]
      end

      # The actuatable source-temperature schedule for a temperature source: its existing constant
      # schedule if it has one, otherwise a new Schedule:Constant assigned to it and to a supply
      # outlet setpoint manager on the source's own outlet.
      #
      # @param source [OpenStudio::Model::PlantComponentTemperatureSource] the temperature source
      # @param model [OpenStudio::Model::Model] the model
      # @return [OpenStudio::Model::ScheduleConstant] the schedule
      def self.ground_hx_source_schedule(source, model)
        existing = source.sourceTemperatureSchedule
        return existing.get.to_ScheduleConstant.get if existing.is_initialized && existing.get.to_ScheduleConstant.is_initialized

        schedule = OpenStudio::Model::ScheduleConstant.new(model)
        schedule.setName("#{source.name.get} Temperature Schedule")
        checked(schedule).setValue(24.0)
        checked(source).setTemperatureSpecificationType('Scheduled')
        checked(source).setSourceTemperatureSchedule(schedule)
        if source.outletModelObject.is_initialized
          manager = OpenStudio::Model::SetpointManagerScheduled.new(model, schedule)
          manager.setName("#{source.name.get} Outlet Setpoint")
          checked(manager).addToNode(source.outletModelObject.get.to_Node.get)
        end
        schedule
      end

      # Install the EMS sensor, actuator, program, and calling manager that drive the ground heat
      # exchanger source schedule from the loop inlet temperature.
      #
      # @param loop [OpenStudio::Model::PlantLoop] the loop
      # @param source [OpenStudio::Model::PlantComponentTemperatureSource] the temperature source
      # @param schedule [OpenStudio::Model::ScheduleConstant] the actuated source schedule
      # @param slope [Float] the reset slope (C per C)
      # @param intercept [Float] the reset intercept (C)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.install_ground_hx_ems(loop, source, schedule, slope, intercept, context)
        name = OpenstudioStandards::HVAC.ems_friendly_name(source.name.get)

        # Built through the EMS builder so this pass creates its objects the same way a declared
        # ems_info section does, including its name-based reuse of sensors and actuators.
        inlet_sensor = EmsBuilder.build_sensor({ name: "#{name}_Inlet_Temp_Sensor",
                                                 variable: 'System Node Temperature',
                                                 keyname: loop.supplyInletNode.handle.to_s }, context)
        actuator = EmsBuilder.build_actuator({ name: "#{name}_Outlet_Temp_Actuator",
                                               component_name: schedule.name.get,
                                               component_type: 'Schedule:Constant',
                                               control_type: 'Schedule Value' }, context)

        body = <<-EMS
          SET Tin = #{inlet_sensor.handle}
          SET Tout = #{slope.round(2)} * Tin + #{intercept.round(1)}
          SET #{actuator.handle} = Tout
        EMS
        program = EmsBuilder.build_program({ name: "#{name}_Temperature_Control", body: body }, context)

        EmsBuilder.build_calling_manager({ name: "#{program.name.get} Calling Manager",
                                           calling_point: 'InsideHVACSystemIterationLoop',
                                           program_names: [program.name.get] }, context)
        nil
      end

      # Build the secondary distribution loop and join it to this primary loop per its
      # +interconnection+ object (a fluid-to-fluid heat exchanger, or a common pipe).
      #
      # @param primary [OpenStudio::Model::PlantLoop] the primary loop
      # @param secondary_spec [Hash] the secondary_loop spec (carries its own interconnection)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.build_secondary_loop(primary, secondary_spec, context)
        secondary_spec = ComponentFactory.deep_symbolize(secondary_spec)
        secondary = build(secondary_spec, context)
        interconnection = secondary_spec[:interconnection]
        if interconnection.nil?
          context.warn("secondary loop '#{secondary.name.get}' has no interconnection; it is not joined to '#{primary.name.get}'")
          return
        end

        case interconnection[:type]
        when 'heat_exchanger'
          join_by_heat_exchanger(primary, secondary, interconnection[:hx] || {}, context)
        when 'common_pipe'
          checked(primary).setCommonPipeSimulation('CommonPipe')
        else
          context.warn("secondary loop interconnection type '#{interconnection[:type]}' is not supported")
        end
        nil
      end

      # Join a secondary loop to its primary with a fluid-to-fluid heat exchanger: the exchanger sits
      # on the secondary loop's supply side (its heat source) and on the primary loop's demand side
      # (drawing from the primary). Adiabatic bypass and outlet pipes complete the secondary supply.
      #
      # @param primary [OpenStudio::Model::PlantLoop] the primary loop
      # @param secondary [OpenStudio::Model::PlantLoop] the secondary loop
      # @param hx_spec [Hash] the heat exchanger spec (hxFluidToFluidObj)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.join_by_heat_exchanger(primary, secondary, hx_spec, context)
        hx = ComponentFactory.build(hx_spec.merge(obj_type: 'HeatExchangerFluidToFluid'), context)
        checked(secondary).addSupplyBranchForComponent(hx)
        checked(primary).addDemandBranchForComponent(hx)

        bypass = OpenStudio::Model::PipeAdiabatic.new(context.model)
        bypass.setName("#{secondary.name.get} HX Bypass")
        checked(secondary).addSupplyBranchForComponent(bypass)
        outlet = OpenStudio::Model::PipeAdiabatic.new(context.model)
        outlet.setName("#{secondary.name.get} Supply Outlet")
        checked(outlet).addToNode(secondary.supplyOutletNode)
        nil
      end
    end
  end
end
