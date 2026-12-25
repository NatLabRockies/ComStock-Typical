module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:AirLoopBuilder
    # Builds an AirLoopHVAC from a creator spec.
    #
    # System layer: it calls the component factory to build each supply/OA component disconnected,
    # then owns all connection — placing supply components in airflow order, building the outdoor
    # air system, and placing the loop setpoint managers. See the two-layer architecture in the
    # implementation plan.
    module AirLoopBuilder
      extend CheckedSetters

      # Build an air loop and connect its components. When the spec sets +existing: true+ the entry
      # is applied to an air loop already in the model (retrofit mode) instead of building a new one.
      #
      # @param spec [Hash] an airLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirLoopHVAC] the connected air loop
      def self.build(spec, context)
        spec = ComponentFactory.deep_symbolize(spec)
        return build_group(spec, context) if spec.key?(:zone_group)

        (ZoneGroups::ENTRY_KEYS - [:zone_group]).each do |key|
          next unless spec.key?(key)

          raise ArgumentError, "#{key} belongs to an entry built for each zone of a zone group, and air system '#{spec[:name]}' has no zone_group"
        end
        return build_existing(spec, context) if spec[:existing]

        dual_duct = spec[:ahu_type].to_s == 'DualDuct'
        air_loop = OpenStudio::Model::AirLoopHVAC.new(context.model, dual_duct)
        context.name_object(air_loop, spec[:name], system: true) if spec[:name]
        StatedValues.note_built(air_loop)
        Metadata.record(air_loop, spec)
        SystemRoles.record(air_loop, spec, SystemRoles::AIR_LOOP_ROLES)

        apply_sizing(air_loop, spec[:design_info]) if spec[:design_info]
        place_supply_components(air_loop, spec[:supply_components] || [], context, dual_duct)
        build_oa_system(air_loop, spec, context) if spec[:oa_control] || spec[:oa_components]
        place_supply_inlet_components(air_loop, spec[:supply_inlet_components] || [], context)
        place_relief_components(air_loop, spec[:relief_components] || [], context)
        place_return_components(air_loop, spec[:return_components] || [], context)
        place_controls(air_loop, spec[:controls] || [], context)
        apply_availability(air_loop, spec[:availability], context) if spec[:availability]

        register_air_loop(air_loop, spec, context)
        air_loop
      end

      # Build an air system entry with zone_group: one air loop for each zone the group selects, for
      # that zone alone (see {ZoneGroups.expand_air_system} for what a zone's copy takes from the
      # entry). A copy is read at the entry's own spec path, so a key counts as read when the build of
      # any zone's system read it. The loops are registered under the entry's name, by zone, so that a
      # zone entry that names the entry is put on its own zone's loop.
      #
      # @param spec [Hash] an airLoop spec with zone_group
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [Array<OpenStudio::Model::AirLoopHVAC>] the air loops, in zone name order
      def self.build_group(spec, context)
        loops = ZoneGroups.expand_air_system(spec, context.model).transform_values do |zone_spec|
          build(spec.respond_to?(:rewrap) ? spec.rewrap(zone_spec) : zone_spec, context)
        end
        ZoneGroups.read_zone_selectors(spec)
        context.register_zone_air_loops(spec[:name], loops)
        loops.values
      end

      # Register the loop under the name the spec declared as well as the name it ended up with.
      # OpenStudio uniquifies a duplicate name, so a second system composed with the same name
      # becomes 'Name 1' in the model; without this, a zone entry naming 'Name' would resolve
      # through the model and attach itself to the first system's loop.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the loop
      # @param spec [Hash] the airLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.register_air_loop(air_loop, spec, context)
        actual = air_loop.name.get
        context.register_air_loop(actual, air_loop)
        declared = spec[:name]
        context.register_air_loop(declared, air_loop) if declared && declared.to_s != actual
        nil
      end

      # Apply a retrofit entry to an air loop already present in the model, matched by name. No new
      # air loop, outdoor air system, night-cycle manager, or ducts are created — only sizing,
      # setpoint managers, outdoor air control and availability are (re)applied, and a key that builds something else is left
      # unread, so the build reports it. A design quantity given as null clears
      # (autosizes) the corresponding field, and +autosize+ autosizes the loop as a whole (see {autosize}).
      # SingleDuct only.
      #
      # @param spec [Hash] an airLoop spec with +existing: true+
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirLoopHVAC, Array] the existing air loop, or those it selects
      # @raise [ArgumentError] when the spec is DualDuct (retrofit is SingleDuct only)
      def self.build_existing(spec, context)
        raise ArgumentError, "retrofit (existing: true) is SingleDuct only; '#{spec[:name]}' is DualDuct" if spec[:ahu_type].to_s == 'DualDuct'

        return RetrofitBuilder.each_selected(spec, 'air_loop', context) { |air_loop, copy| change(air_loop, copy, context) } if spec[:select]

        change(context.air_loop(spec[:name]), spec, context)
      end

      # Change an air loop of the model as an entry with +existing: true+ says (see {build_existing}).
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param spec [Hash] the entry
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirLoopHVAC] the air loop
      def self.change(air_loop, spec, context)
        Metadata.record(air_loop, spec)
        SystemRoles.record(air_loop, spec, SystemRoles::AIR_LOOP_ROLES)
        autosize(air_loop) if spec[:autosize]
        apply_sizing(air_loop, spec[:design_info], clear_nulls: true) if spec[:design_info]
        place_controls(air_loop, spec[:controls] || [], context)
        change_oa_control(air_loop, spec[:oa_control], context) if spec[:oa_control]
        apply_availability(air_loop, spec[:availability], context) if spec[:availability]
        context.register_air_loop(air_loop.name.get, air_loop)
        air_loop
      end

      # Autosize an air loop: its design supply air flow, the design outdoor air flow and the design
      # capacities of its system sizing, and the terminals of its zones. OpenStudio also autosizes the
      # fractions of variable volume and fan powered terminals then. The outdoor air controller, fans, coils
      # and unitary systems are left alone.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @return [void]
      def self.autosize(air_loop)
        air_loop.autosizeDesignSupplyAirFlowRate
        StatedValues.forget(air_loop, ['setDesignSupplyAirFlowRate'])
        sizing = air_loop.sizingSystem
        %w[DesignOutdoorAirFlowRate CoolingDesignCapacity HeatingDesignCapacity].each { |size| sizing.public_send("autosize#{size}") }
        StatedValues.forget(sizing, ['setDesignOutdoorAirFlowRate'])
        terminals = air_loop.demandComponents.select { |component| SystemRoles.type(component).start_with?('AirTerminal') }
        terminals.each { |terminal| ComponentFactory.autosize(SystemRoles.concrete(terminal)) }
        nil
      end

      # Change what a spec states of the outdoor air control of an air loop the model has.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param oa_control [Hash] the oa_control spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when the air loop has no outdoor air system
      def self.change_oa_control(air_loop, oa_control, context)
        outdoor_air = air_loop.airLoopHVACOutdoorAirSystem
        raise ArgumentError, "air loop '#{air_loop.nameString}' has no outdoor air system for oa_control to change" if outdoor_air.empty?

        apply_oa_control(outdoor_air.get.getControllerOutdoorAir, oa_control, context, existing: true)
      end

      # Apply the SizingSystem fields the builder currently supports.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param design [Hash] the design_info spec
      # @param clear_nulls [Boolean] in retrofit mode, autosize a field whose design key is null
      # @return [void]
      def self.apply_sizing(air_loop, design, clear_nulls: false)
        if design[:use_standard_sizing]
          apply_standard_sizing(air_loop, design)
        else
          sizing = air_loop.sizingSystem
          cooling_sat = Quantities.resolve(design, 'des_cool_sat', :temperature)
          checked(sizing).setCentralCoolingDesignSupplyAirTemperature(cooling_sat) unless cooling_sat.nil?
          heating_sat = Quantities.resolve(design, 'des_heat_sat', :temperature)
          checked(sizing).setCentralHeatingDesignSupplyAirTemperature(heating_sat) unless heating_sat.nil?
          preheat_sat = Quantities.resolve(design, 'des_preheat_sat', :temperature)
          checked(sizing).setPreheatDesignTemperature(preheat_sat) unless preheat_sat.nil?
          precool_sat = Quantities.resolve(design, 'des_precool_sat', :temperature)
          checked(sizing).setPrecoolDesignTemperature(precool_sat) unless precool_sat.nil?
          apply_all_outdoor_air(sizing) if design[:all_outdoor_air]
          checked(sizing).setSizingOption(design[:sizing_option]) if design[:sizing_option]
          # Stated explicitly, the ratio applies on this path too (the standard path defaults it).
          if design.key?(:min_sys_airflow_ratio)
            OpenstudioStandards::HVAC.set_air_loop_system_sizing_heating_airflow_ratio(sizing, design[:min_sys_airflow_ratio])
          end
          checked(sizing).setAllOutdoorAirinCooling(design[:all_oa_in_cooling]) unless design[:all_oa_in_cooling].nil?
          checked(sizing).setAllOutdoorAirinHeating(design[:all_oa_in_heating]) unless design[:all_oa_in_heating].nil?
        end
        apply_supply_airflow(air_loop, design, clear_nulls)
        return_fraction = design[:des_return_airflow_frac]
        unless return_fraction.nil?
          raise ArgumentError, "'des_return_airflow_frac' must be from 0 to 1, not #{return_fraction}" unless return_fraction.between?(0, 1)

          checked(air_loop).setDesignReturnAirFlowFractionofSupplyAirFlow(return_fraction)
        end
        apply_sizing_fields(air_loop, design)
        nil
      end

      # Size a system as 100% outdoor air (a dedicated outdoor air system): on the ventilation
      # requirement, delivering all outdoor air in both cooling and heating.
      #
      # @param sizing [OpenStudio::Model::SizingSystem] the air loop's system sizing
      # @return [void]
      def self.apply_all_outdoor_air(sizing)
        checked(sizing, 'design_info.all_outdoor_air').setTypeofLoadtoSizeOn('VentilationRequirement')
        checked(sizing, 'design_info.all_outdoor_air').setAllOutdoorAirinCooling(true)
        checked(sizing, 'design_info.all_outdoor_air').setAllOutdoorAirinHeating(true)
        checked(sizing, 'design_info.all_outdoor_air').setSystemOutdoorAirMethod('ZoneSum')
        nil
      end

      # Apply the SizingSystem fields a design_info may set whichever sizing path it takes: the
      # standard sizing defaults do not cover them, so they are applied on top.
      #
      # A DOAS sets the load type and all-outdoor-air fields individually rather than through the
      # all_outdoor_air bundle, which would also force the system outdoor air method to ZoneSum.
      # +central_heating_max_flow_ratio+ is the name the legacy system composers used for
      # +des_heat_flow_ratio+ and is still read.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param design [Hash] the design_info spec
      # @return [void]
      # @raise [ArgumentError] when OpenStudio rejects a choice field
      def self.apply_sizing_fields(air_loop, design)
        sizing = air_loop.sizingSystem
        choices = { load_type: :setTypeofLoadtoSizeOn, des_sys_oa_method: :setSystemOutdoorAirMethod,
                    central_clg_capacity_ctrl_method: :setCentralCoolingCapacityControlMethod,
                    clg_dsgn_airflow_method: :setCoolingDesignAirFlowMethod,
                    htg_dsgn_airflow_method: :setHeatingDesignAirFlowMethod }
        choices.each do |key, setter|
          checked(sizing, "design_info.#{key}").public_send(setter, design[key]) unless design[key].nil?
        end
        outdoor_air = Quantities.resolve(design, 'des_outdoor_airflow', :air_flow)
        checked(sizing).setDesignOutdoorAirFlowRate(outdoor_air) unless outdoor_air.nil?
        ratio = design.fetch(:des_heat_flow_ratio) { design[:central_heating_max_flow_ratio] }
        checked(sizing).setCentralHeatingMaximumSystemAirFlowRatio(ratio) unless ratio.nil?
        { preheat_hr_kgpkg: :setPreheatDesignHumidityRatio, precool_hr_kgpkg: :setPrecoolDesignHumidityRatio,
          central_clg_hr_kgpkg: :setCentralCoolingDesignSupplyAirHumidityRatio,
          central_htg_hr_kgpkg: :setCentralHeatingDesignSupplyAirHumidityRatio }.each do |key, setter|
          checked(sizing, "design_info.#{key}").public_send(setter, design[key]) unless design[key].nil?
        end
        nil
      end

      # Apply the standard air-loop SizingSystem defaults by delegating to the shared sizing helper,
      # taking preheat/precool/cooling/heating supply air temperatures from the design_info (with the
      # conventional defaults) and the minimum system airflow ratio from +min_sys_airflow_ratio+:
      # a number pins it, 'autosize' lets EnergyPlus derive it from the zones' heating design flows,
      # and a spec that says nothing keeps the conventional 0.3.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param design [Hash] the design_info spec
      # @return [void]
      def self.apply_standard_sizing(air_loop, design)
        temperatures = {
          'prehtg_dsgn_sup_air_temp_c' => Quantities.resolve(design, 'des_preheat_sat', :temperature) || OpenStudio.convert(45.0, 'F', 'C').get,
          'preclg_dsgn_sup_air_temp_c' => Quantities.resolve(design, 'des_precool_sat', :temperature) || OpenStudio.convert(55.0, 'F', 'C').get,
          'htg_dsgn_sup_air_temp_c' => Quantities.resolve(design, 'des_heat_sat', :temperature) || OpenStudio.convert(55.0, 'F', 'C').get,
          'clg_dsgn_sup_air_temp_c' => Quantities.resolve(design, 'des_cool_sat', :temperature) || OpenStudio.convert(55.0, 'F', 'C').get
        }
        ratio = design.key?(:min_sys_airflow_ratio) ? design[:min_sys_airflow_ratio] : 0.3
        sizing = OpenstudioStandards::HVAC.set_air_loop_system_sizing(air_loop, temperatures,
                                                                     minimum_system_airflow_ratio: ratio,
                                                                     sizing_option: design[:sizing_option] || 'Coincident')
        # all_outdoor_air applies on top of the standard defaults, as it does without them
        apply_all_outdoor_air(sizing) if design[:all_outdoor_air]
        checked(sizing).setAllOutdoorAirinCooling(design[:all_oa_in_cooling]) unless design[:all_oa_in_cooling].nil?
        checked(sizing).setAllOutdoorAirinHeating(design[:all_oa_in_heating]) unless design[:all_oa_in_heating].nil?
        nil
      end

      # Apply the design supply air flow rate, honoring the retrofit null-clears-to-autosize rule.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param design [Hash] the design_info spec
      # @param clear_nulls [Boolean] autosize when a design airflow key is present but null
      # @return [void]
      def self.apply_supply_airflow(air_loop, design, clear_nulls)
        if clear_nulls && airflow_cleared?(design)
          air_loop.autosizeDesignSupplyAirFlowRate
          return
        end
        flow = Quantities.resolve(design, 'des_supply_airflow', :air_flow)
        checked(air_loop).setDesignSupplyAirFlowRate(flow) unless flow.nil?
        nil
      end

      # Whether the design supply airflow is explicitly cleared (a present-but-null unit key).
      #
      # @param design [Hash] the design_info spec
      # @return [Boolean] true when either airflow unit key is present with a null value
      def self.airflow_cleared?(design)
        (design.key?(:des_supply_airflow_cfm) && design[:des_supply_airflow_cfm].nil?) ||
          (design.key?(:des_supply_airflow_m3s) && design[:des_supply_airflow_m3s].nil?)
      end

      # Place the supply components in airflow order (supply inlet toward supply outlet). Each is
      # added at the supply outlet node in list order, so the first entry ends up nearest the
      # mixed-air inlet and the last nearest the discharge. On a DualDuct loop a component's +branch+
      # index selects which of the two supply outlet nodes it is placed on. Inline setpoint managers
      # are placed on the same node, or where their +spm_node+ says.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param specs [Array<Hash>] the supply component (or setpoint manager) specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param dual_duct [Boolean] whether the air loop is a dual-duct loop
      # @return [void]
      def self.place_supply_components(air_loop, specs, context, dual_duct)
        specs.each do |raw|
          entry = ComponentFactory.symbolize(raw)
          node = supply_node(air_loop, entry, dual_duct)
          if entry[:spm_type]
            SetpointManagerFactory.place(SetpointManagerFactory.build(entry, context), entry, air_loop, node, context)
          else
            checked(ComponentFactory.build(entry, context)).addToNode(node)
          end
        end
        nil
      end

      # Place components on the supply inlet node, upstream of the outdoor air system. Run after the
      # outdoor air system is built, so each component added at the supply inlet node ends up upstream
      # of the OA mixing box (the legacy DOAS puts its exhaust fan here). Because each +addToNode+ at
      # the inlet inserts the new component as the most-upstream one, the first spec ends up nearest
      # the OA system and the last spec ends up most upstream at the very inlet.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param specs [Array<Hash>] the supply component specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_supply_inlet_components(air_loop, specs, context)
        with_heat_recovery_on_return_air(air_loop) do
          specs.each do |raw|
            checked(ComponentFactory.build(ComponentFactory.symbolize(raw), context)).addToNode(air_loop.supplyInletNode)
          end
        end
        nil
      end

      # Do something that can put a component between the outdoor air system and the node its return air
      # came from, such as a fan on the return air. The setpoint managers that control heat recovery
      # work from the condition of the return air at the outdoor air system, so they go on to its new node.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @return [void]
      def self.with_heat_recovery_on_return_air(air_loop)
        return_air = lambda do
          outdoor_air = air_loop.airLoopHVACOutdoorAirSystem
          node = outdoor_air.get.returnAirModelObject if outdoor_air.is_initialized
          node.get.to_Node.get if node&.is_initialized
        end
        before = return_air.call
        yield
        after = return_air.call
        return if before.nil? || after.nil? || before.handle == after.handle

        air_loop.model.getSetpointManagerOutdoorAirPretreats.each do |manager|
          node = manager.returnAirStreamNode
          checked(manager, 'spm_type').setReturnAirStreamNode(after) if node.is_initialized && node.get.handle == before.handle
        end
        nil
      end

      # The supply node a component is placed on: the single supply outlet, or the DualDuct branch
      # node its +branch+ index selects.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param entry [Hash] the component spec
      # @param dual_duct [Boolean] whether the air loop is a dual-duct loop
      # @return [OpenStudio::Model::Node] the node
      def self.supply_node(air_loop, entry, dual_duct)
        return air_loop.supplyOutletNode unless dual_duct

        air_loop.supplyOutletNodes[entry[:branch] || 0]
      end

      # Place components on the relief (exhaust) air stream. Requires an outdoor air system.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param specs [Array<Hash>] the relief_components specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_relief_components(air_loop, specs, context)
        place_on_stream(air_loop, specs, air_loop.reliefAirNode, 'relief_components', context)
      end

      # Place components on the return air stream. Requires an outdoor air system.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param specs [Array<Hash>] the return_components specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_return_components(air_loop, specs, context)
        with_heat_recovery_on_return_air(air_loop) { place_on_stream(air_loop, specs, air_loop.returnAirNode, 'return_components', context) }
      end

      # Build and place a list of components on a stream node, warning when the node is absent.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param specs [Array<Hash>] the component specs
      # @param node [OpenStudio::Model::OptionalNode] the target node
      # @param label [String] the stream name, for messaging
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_on_stream(air_loop, specs, node, label, context)
        return if specs.empty?

        unless node.is_initialized
          context.warn("#{label} on '#{air_loop.name.get}' require an outdoor air system; skipping")
          return
        end

        node = node.get
        specs.each { |raw| checked(ComponentFactory.build(ComponentFactory.symbolize(raw), context)).addToNode(node) }
        nil
      end

      # Build the outdoor air system and its controller from the spec.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param spec [Hash] the airLoop spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirLoopHVACOutdoorAirSystem] the outdoor air system
      def self.build_oa_system(air_loop, spec, context)
        controller = OpenStudio::Model::ControllerOutdoorAir.new(context.model)
        controller_name = (spec[:oa_control] || {})[:controller_name]
        if controller_name
          context.name_object(controller, controller_name, 'oa_control.controller_name')
        else
          controller.setName("#{air_loop.name.get} OA System Controller")
        end
        apply_oa_control(controller, spec[:oa_control], context) if spec[:oa_control]

        oa_system = OpenStudio::Model::AirLoopHVACOutdoorAirSystem.new(context.model, controller)
        oa_system.setName("#{air_loop.name.get} OA System")
        checked(oa_system).addToNode(air_loop.supplyInletNode)
        place_oa_components(oa_system, spec[:oa_components] || [], context)
        oa_system
      end

      # Apply outdoor air controller fields (ventilation and economizer) from the oa_control spec.
      #
      # @param controller [OpenStudio::Model::ControllerOutdoorAir] the controller
      # @param oa_control [Hash] the oa_control spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @param existing [Boolean] the controller is one the model has, which keeps what the spec leaves out
      # @return [void]
      def self.apply_oa_control(controller, oa_control, context, existing: false)
        ventilation = oa_control[:ventilation] || {}
        # The minimum outdoor air flow autosizes when the spec does not give one: a controller left at
        # the OpenStudio default carries a hard zero, which is not the same system.
        min_flow = Quantities.resolve(ventilation, 'min_oa_flow', :air_flow)
        if !min_flow.nil?
          checked(controller).setMinimumOutdoorAirFlowRate(min_flow)
        elsif !existing
          controller.autosizeMinimumOutdoorAirFlowRate
        end
        max_flow = Quantities.resolve(ventilation, 'max_oa_flow', :air_flow)
        checked(controller).setMaximumOutdoorAirFlowRate(max_flow) unless max_flow.nil?
        if ventilation[:min_oa_sch_name]
          checked(controller, 'ventilation.min_oa_sch_name').setMinimumOutdoorAirSchedule(context.schedule(ventilation[:min_oa_sch_name]))
        end
        checked(controller, 'ventilation.min_limit_type').setMinimumLimitType(ventilation[:min_limit_type]) if ventilation[:min_limit_type]
        if ventilation[:min_oa_frac_sch_name]
          checked(controller, 'ventilation.min_oa_frac_sch_name').setMinimumFractionofOutdoorAirSchedule(context.schedule(ventilation[:min_oa_frac_sch_name]))
        end
        if %i[controller_mv_name controller_mv_sch_name sys_oa_method dcv].any? { |key| !ventilation[key].nil? }
          mechanical_ventilation = controller.controllerMechanicalVentilation
          context.name_object(mechanical_ventilation, ventilation[:controller_mv_name], 'ventilation.controller_mv_name') if ventilation[:controller_mv_name]
          checked(mechanical_ventilation).setSystemOutdoorAirMethod(ventilation[:sys_oa_method]) if ventilation[:sys_oa_method]
          checked(mechanical_ventilation).setDemandControlledVentilation(ventilation[:dcv]) unless ventilation[:dcv].nil?
          if ventilation[:controller_mv_sch_name]
            checked(mechanical_ventilation, 'ventilation.controller_mv_sch_name').setAvailabilitySchedule(context.schedule(ventilation[:controller_mv_sch_name]))
          end
        end

        economizer = oa_control[:economizer] || {}
        checked(controller, 'economizer.type').setEconomizerControlType(economizer[:type]) if economizer[:type]
        max_db = Quantities.resolve(economizer, 'max_db', :temperature)
        checked(controller).setEconomizerMaximumLimitDryBulbTemperature(max_db) unless max_db.nil?
        min_db = Quantities.resolve(economizer, 'min_db', :temperature)
        checked(controller).setEconomizerMinimumLimitDryBulbTemperature(min_db) unless min_db.nil?
        max_enthalpy = Quantities.resolve(economizer, 'max_enth', :enthalpy)
        checked(controller).setEconomizerMaximumLimitEnthalpy(max_enthalpy) unless max_enthalpy.nil?
        max_dewpoint = Quantities.resolve(economizer, 'max_dewpoint', :temperature)
        checked(controller).setEconomizerMaximumLimitDewpointTemperature(max_dewpoint) unless max_dewpoint.nil?
        if economizer[:control_action]
          checked(controller, 'economizer.control_action').setEconomizerControlActionType(economizer[:control_action])
        end
        checked(controller, 'economizer.lockout_type').setLockoutType(economizer[:lockout_type]) if economizer[:lockout_type]
        checked(controller, 'economizer.min_limit_type').setMinimumLimitType(economizer[:min_limit_type]) if economizer[:min_limit_type]
        reset_stated(controller, :resetEconomizerMinimumLimitDryBulbTemperature) if economizer[:reset_min_db]
        reset_stated(controller, :resetEconomizerMaximumLimitDryBulbTemperature) if economizer[:reset_max_db]
        reset_stated(controller, :resetEconomizerMaximumLimitEnthalpy) if economizer[:reset_max_enthalpy]
        reset_stated(controller, :resetEconomizerMaximumLimitDewpointTemperature) if economizer[:reset_max_dewpoint]
        reset_stated(controller, :resetMaximumFractionofOutdoorAirSchedule) if economizer[:reset_max_oa_frac_sch]
        if economizer[:max_oa_frac_sch_name]
          checked(controller, 'economizer.max_oa_frac_sch_name').setMaximumFractionofOutdoorAirSchedule(context.schedule(economizer[:max_oa_frac_sch_name]))
        end
        checked(controller).setHeatRecoveryBypassControlType(economizer[:heat_recovery_bypass_ctrl_type]) if economizer[:heat_recovery_bypass_ctrl_type]
        nil
      end

      # Clear a field the spec states is to be empty.
      #
      # @param object [OpenStudio::Model::ModelObject] the object
      # @param reset [Symbol] its reset method
      # @return [void]
      def self.reset_stated(object, reset)
        object.public_send(reset)
        StatedValues.note(object, reset, [])
        nil
      end

      # Place components on the outdoor air stream, outboard-most first. A setpoint manager in the list
      # goes on the outlet of the component listed before it.
      #
      # @param oa_system [OpenStudio::Model::AirLoopHVACOutdoorAirSystem] the outdoor air system
      # @param specs [Array<Hash>] the oa_components specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_oa_components(oa_system, specs, context)
        node = oa_system.outboardOANode
        return unless node.is_initialized

        node = node.get
        component = nil
        specs.each do |raw|
          entry = ComponentFactory.symbolize(raw)
          next place_oa_setpoint_manager(oa_system, component, entry, context) if entry[:spm_type]

          node = SystemRoles.air_outlet_node(component) unless component.nil?
          component = ComponentFactory.build(entry, context)
          checked(component).addToNode(node)
        end
        nil
      end

      # Place a setpoint manager on the outlet of a component of the outdoor air stream. One that
      # controls heat recovery (OAPretreat) works from four nodes, which are those of the outdoor air
      # system: its mixed air node, whose setpoint it is to help reach, and its outdoor and return air.
      #
      # @param oa_system [OpenStudio::Model::AirLoopHVACOutdoorAirSystem] the outdoor air system
      # @param component [OpenStudio::Model::HVACComponent, nil] the component listed before it
      # @param spec [Hash] the setpoint manager spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when no component is listed before it
      def self.place_oa_setpoint_manager(oa_system, component, spec, context)
        raise ArgumentError, "oa_components: setpoint manager #{spec[:spm_type]} has to follow the component whose outlet it is on" if component.nil?

        manager = SetpointManagerFactory.build(spec, context)
        pretreat = manager.to_SetpointManagerOutdoorAirPretreat
        if pretreat.is_initialized
          mixed_air = oa_system.mixedAirModelObject.get.to_Node.get
          checked(pretreat.get, 'spm_type').setReferenceSetpointNode(mixed_air)
          checked(pretreat.get, 'spm_type').setMixedAirStreamNode(mixed_air)
          checked(pretreat.get, 'spm_type').setOutdoorAirStreamNode(oa_system.outboardOANode.get)
          checked(pretreat.get, 'spm_type').setReturnAirStreamNode(oa_system.returnAirModelObject.get.to_Node.get)
        end
        checked(manager).addToNode(SystemRoles.air_outlet_node(component))
        nil
      end

      # Build and place the supply-side setpoint managers. Each goes on its type-default node — the
      # mixed-air node for a MixedAir manager, otherwise the supply outlet — unless a +spm_node+
      # override targets a named supply component's outlet (see {SetpointManagerFactory.place}).
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param specs [Array<Hash>] the controls specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.place_controls(air_loop, specs, context)
        specs.each do |spm_spec|
          manager = SetpointManagerFactory.build(spm_spec, context)
          SetpointManagerFactory.place(manager, spm_spec, air_loop, default_control_node(air_loop, spm_spec), context)
        end
        nil
      end

      # The type-default node for a supply setpoint manager: the mixed-air node for a MixedAir
      # manager when the loop has an outdoor air system, otherwise the supply outlet node.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param spec [Hash] the setpoint manager spec
      # @return [OpenStudio::Model::Node] the node
      def self.default_control_node(air_loop, spec)
        if spec[:spm_type].to_s == 'MixedAir'
          oa_system = air_loop.airLoopHVACOutdoorAirSystem
          if oa_system.is_initialized && oa_system.get.mixedAirModelObject.is_initialized
            return oa_system.get.mixedAirModelObject.get.to_Node.get
          end
        end
        air_loop.supplyOutletNode
      end

      # The program calling manager of the programs {run_on_zone_load} writes, one for the model.
      ZONE_LOAD_CALLING_MANAGER = 'Zone Load Availability Program Calling Manager'.freeze

      # Apply the availability schedule or zone load control, and night-cycle control.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param availability [Hash] the availability spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when both a schedule and a zone load are given
      def self.apply_availability(air_loop, availability, context)
        if availability[:on_zone_load]
          if availability[:schedule_name]
            raise ArgumentError, "availability of '#{air_loop.name}' gives schedule_name and on_zone_load, which each decide when the loop runs: give one"
          end

          run_on_zone_load(air_loop, availability[:on_zone_load], context)
        end
        checked(air_loop).setAvailabilitySchedule(context.schedule(availability[:schedule_name])) if availability[:schedule_name]
        night_cycle = availability[:night_cycle]
        return if night_cycle.nil?

        checked(air_loop).setNightCycleControlType(night_cycle[:control_type]) if night_cycle[:control_type]
        if night_cycle[:run_time_s]
          manager = air_loop.availabilityManagers[0]
          checked(manager.to_AvailabilityManagerNightCycle.get).setCyclingRunTime(night_cycle[:run_time_s]) if manager&.to_AvailabilityManagerNightCycle&.is_initialized
        end
        nil
      end

      # Make an air loop available only while a zone has a load: an EnergyManagementSystem program
      # writes the loop's availability schedule from the load the zone's thermostat predicts.
      #
      # @param air_loop [OpenStudio::Model::AirLoopHVAC] the air loop
      # @param spec [Hash] the on_zone_load spec (load, control_zone_name)
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.run_on_zone_load(air_loop, spec, context)
        model = context.model
        zone = context.zone(spec[:control_zone_name])
        cooling = ComponentFactory.choice(spec, :load, %w[Cooling Heating]) == 'Cooling'
        unless zone.thermostat.is_initialized
          context.warn("air loop '#{air_loop.name}' runs on the load of zone '#{zone.name}', which has no thermostat and so no load")
        end

        schedule = OpenStudio::Model::ScheduleConstant.new(model)
        context.name_object(schedule, "#{air_loop.name} Availability Sch")
        checked(schedule).setValue(1)
        checked(air_loop).setAvailabilitySchedule(schedule)

        # a zone has one sensor of each load, whatever number of loops it runs
        loop_id = HVAC.ems_friendly_name(air_loop.name)
        sensor = EmsBuilder.build_sensor({ name: "#{HVAC.ems_friendly_name(zone.name.to_s.delete(':'))}_#{cooling ? 'Clg' : 'Htg'}_Load_Sensor",
                                           variable: "Zone Predicted Sensible Load to #{cooling ? 'Cooling' : 'Heating'} Setpoint Heat Transfer Rate",
                                           keyname: zone.handle.to_s }, context)
        actuator = OpenStudio::Model::EnergyManagementSystemActuator.new(schedule, 'Schedule:Constant', 'Schedule Value')
        context.name_object(actuator, "#{loop_id}_Availability_Actuator")
        # the predicted load is negative when the zone needs cooling
        program = EmsBuilder.build_program({ name: "#{loop_id}_Availability_Control",
                                             body: "IF #{sensor.name} #{cooling ? '<' : '>'} 0.0\nSET #{actuator.name} = 1\nELSE\nSET #{actuator.name} = 0\nENDIF" }, context)

        manager = model.getEnergyManagementSystemProgramCallingManagerByName(ZONE_LOAD_CALLING_MANAGER)
        if manager.is_initialized
          checked(manager.get).addProgram(program)
        else
          EmsBuilder.build_calling_manager({ name: ZONE_LOAD_CALLING_MANAGER, calling_point: 'AfterPredictorAfterHVACManagers',
                                             program_names: [program.nameString] }, context)
        end
        nil
      end
    end
  end
end
