module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:UnitarySystem
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @param spec [Hash] an AirLoopHVACUnitarySystem spec with a +components+ list
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirLoopHVACUnitarySystem] the unitary system with its sub-components assigned
      def self.build_unitary_system(spec, context)
        unitary = OpenStudio::Model::AirLoopHVACUnitarySystem.new(context.model)
        assign_unitary_subcomponents(unitary, spec[:components] || [], context)

        checked(unitary).setControlType(spec[:control_type]) if spec[:control_type]
        checked(unitary).setDehumidificationControlType(spec[:dehum_ctrl_type]) if spec[:dehum_ctrl_type]
        checked(unitary).setLatentLoadControl(spec[:latent_ctrl]) if spec[:latent_ctrl]
        fan_operation = spec[:fan_operation] || {}
        checked(unitary).setFanPlacement(fan_operation[:placement]) if fan_operation[:placement]
        checked(unitary).setSupplyAirFanOperatingModeSchedule(context.schedule(fan_operation[:op_mode_sch_name])) if fan_operation[:op_mode_sch_name]
        checked(unitary).setControllingZoneorThermostatLocation(context.zone(spec[:control_zone_name])) if spec[:control_zone_name]
        max_supply = Quantities.resolve(spec, 'max_supply_air_temp', :temperature)
        checked(unitary).setMaximumSupplyAirTemperature(max_supply) unless max_supply.nil?
        supplemental_max_oat = Quantities.resolve(spec, 'supplemental_max_oat', :temperature)
        checked(unitary).setMaximumOutdoorDryBulbTemperatureforSupplementalHeaterOperation(supplemental_max_oat) unless supplemental_max_oat.nil?
        checked(unitary).setDXHeatingCoilSizingRatio(spec[:dx_heating_sizing_ratio]) unless spec[:dx_heating_sizing_ratio].nil?
        apply_operating_airflows(unitary, spec[:operating_airflows]) if spec[:operating_airflows]
        apply_multispeed_performance(unitary, symbolize(spec[:multispeed_performance]), spec, context) if spec[:multispeed_performance]
        unitary
      end

      # Give a unitary system with a multispeed DX coil its own UnitarySystemPerformance:Multispeed.
      # EnergyPlus takes the no-load air flow of such a unit from that object, as a ratio, and not from
      # the unit. OpenStudio writes one with the ratio at 1 for a unit that has none, so that its fan
      # runs at the full air flow without a load.
      #
      # The ratios a spec leaves out are those of the air flows it gives: each stage's rated air flow
      # over the unit's in the same mode (1 where a coil has fewer stages), and the no-load air flow
      # over the one EnergyPlus applies the ratio to, the lower of the unit's cooling and heating air
      # flows with a multispeed heating coil and its cooling air flow without.
      #
      # @param unitary [OpenStudio::Model::AirLoopHVACUnitarySystem] the unit, with its coils and air flows
      # @param performance [Hash] the multispeed_performance spec
      # @param spec [Hash] the unit's spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when the unit has no multispeed DX coil, or a ratio neither is given nor
      #   follows from the air flows
      def self.apply_multispeed_performance(unitary, performance, spec, context)
        cooling = unitary.coolingCoil.is_initialized ? unitary.coolingCoil.get.to_CoilCoolingDXMultiSpeed : nil
        heating = unitary.heatingCoil.is_initialized ? unitary.heatingCoil.get.to_CoilHeatingDXMultiSpeed : nil
        cooling = cooling&.is_initialized ? cooling.get.stages : []
        heating = heating&.is_initialized ? heating.get.stages : []
        raise ArgumentError, "unit '#{spec[:name]}' has multispeed_performance and no multispeed DX coil" if cooling.empty? && heating.empty?

        flows = multispeed_flows(unitary, heating, cooling)
        ratios = performance[:stage_flow_ratios]&.map { |ratio| symbolize(ratio).values_at(:heating, :cooling) }
        ratios ||= flows && (0...[heating.size, cooling.size].max).map do |stage|
          [[heating, :heating], [cooling, :cooling]].map { |stages, mode| stage < stages.size ? stages[stage].ratedAirFlowRate.get / flows[mode] : 1.0 }
        end
        no_load = performance[:no_load_flow_ratio]
        no_load_flow = Quantities.resolve(spec[:operating_airflows] || {}, 'no_load', :air_flow)
        no_load = (no_load_flow / (heating.empty? ? flows[:cooling] : flows.values.min)).clamp(0.0, 1.0) if no_load.nil? && flows && no_load_flow
        if ratios.nil? || no_load.nil?
          raise ArgumentError, "unit '#{spec[:name]}': multispeed_performance needs #{ratios.nil? ? 'stage_flow_ratios' : 'no_load_flow_ratio'}, or the air flows of the stages and of operating_airflows to take it from"
        end

        object = OpenStudio::Model::UnitarySystemPerformanceMultispeed.new(context.model)
        object.setName(performance[:name] || "#{spec[:name]} Unitary System Performance")
        checked(object).setSingleModeOperation(performance[:single_mode_operation]) unless performance[:single_mode_operation].nil?
        checked(object, 'multispeed_performance.no_load_flow_ratio').setNoLoadSupplyAirflowRateRatio(no_load)
        fields = ratios.map { |heating_ratio, cooling_ratio| OpenStudio::Model::SupplyAirflowRatioField.new(heating_ratio || 1.0, cooling_ratio || 1.0) }
        checked(object, 'multispeed_performance.stage_flow_ratios').setSupplyAirflowRatioFields(fields)
        checked(unitary, 'multispeed_performance').setDesignSpecificationMultispeedObject(object)
        nil
      end

      # @return [Hash, nil] the unit's heating and cooling air flows (m3/s), or nil unless it and every
      #   stage of its coils have theirs
      def self.multispeed_flows(unitary, heating, cooling)
        flows = { heating: unitary.supplyAirFlowRateDuringHeatingOperation, cooling: unitary.supplyAirFlowRateDuringCoolingOperation }
        return nil unless flows.values.all?(&:is_initialized) && (heating + cooling).all? { |stage| stage.ratedAirFlowRate.is_initialized }

        flows.transform_values(&:get)
      end

      # Build the unitary sub-components via the factory and assign each by inferred role.
      #
      # @param unitary [OpenStudio::Model::AirLoopHVACUnitarySystem] the unitary system
      # @param specs [Array<Hash>] the sub-component specs
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.assign_unitary_subcomponents(unitary, specs, context)
        heating_assigned = false
        specs.each do |raw|
          sub_spec = symbolize(raw)
          object = build(sub_spec, context)
          kind = component_kind(object)
          case kind
          when :fan
            checked(unitary).setSupplyFan(object)
          when :cooling
            checked(unitary).setCoolingCoil(object)
          when :heating
            if sub_spec[:role] == 'supplemental' || heating_assigned
              checked(unitary).setSupplementalHeatingCoil(object)
            else
              checked(unitary).setHeatingCoil(object)
              heating_assigned = true
            end
          end
        end
        nil
      end

      # Apply a unit's air flows by operating mode from its operating_airflows block: the supply air
      # flow while cooling, while heating, and with no load, and on the units that have them the
      # outdoor air flows in the same three modes.
      #
      # +autosize+ sizes the supply airflows the block does not give from the design run. Left off on
      # a unitary system, an airflow the spec does not give keeps the 'None' method, which is a
      # different system: it supplies no air in that operating mode rather than its design flow.
      #
      # @param unit [OpenStudio::Model::ModelObject] a unitary system, a changeover bypass unit, or a
      #   zone water-to-air heat pump
      # @param airflows [Hash] the operating_airflows spec
      # @param supply [String] what the unit calls its supply air flow in its setter names
      # @param no_load [String] how the unit's setter names end for the no-load mode
      # @param outdoor_air [Boolean] whether the unit has outdoor air flows by operating mode
      # @return [void]
      def self.apply_operating_airflows(unit, airflows, supply: 'SupplyAirFlowRate', no_load: 'WhenNoCoolingorHeatingisRequired', outdoor_air: false)
        { 'cooling' => 'DuringCoolingOperation', 'heating' => 'DuringHeatingOperation', 'no_load' => no_load }.each do |mode, ending|
          flow = Quantities.resolve(airflows, mode, :air_flow)
          if flow.nil?
            unit.public_send("autosize#{supply}#{ending}") if airflows[:autosize]
          else
            checked(unit, "operating_airflows.#{mode}").public_send("set#{supply}#{ending}", flow)
          end
          next unless outdoor_air

          outdoor_flow = Quantities.resolve(airflows, "oa_#{mode}", :air_flow)
          checked(unit, "operating_airflows.oa_#{mode}").public_send("setOutdoorAirFlowRate#{ending}", outdoor_flow) unless outdoor_flow.nil?
        end
        nil
      end

      # @param spec [Hash] an AirLoopHVACUnitaryHeatCoolVAVChangeoverBypass spec with a +components+ list
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::AirLoopHVACUnitaryHeatCoolVAVChangeoverBypass] the unitary system
      def self.build_unitary_changeover_bypass(spec, context)
        fan = nil
        cooling = nil
        heating = nil
        (spec[:components] || []).each do |raw|
          object = build(symbolize(raw), context)
          case component_kind(object)
          when :fan then fan = object
          when :cooling then cooling = object
          when :heating then heating = object
          end
        end
        unitary = OpenStudio::Model::AirLoopHVACUnitaryHeatCoolVAVChangeoverBypass.new(context.model, fan, cooling, heating)
        checked(unitary).setPriorityControlMode(spec[:priority_ctrl_mode]) if spec[:priority_ctrl_mode]
        fan_operation = spec[:fan_operation] || {}
        checked(unitary).setSupplyAirFanPlacement(fan_operation[:placement]) if fan_operation[:placement]
        checked(unitary).setSupplyAirFanOperatingModeSchedule(context.schedule(fan_operation[:op_mode_sch_name])) if fan_operation[:op_mode_sch_name]
        checked(unitary).setDehumidificationControlType(spec[:dehum_ctrl_type]) if spec[:dehum_ctrl_type]
        if spec[:operating_airflows]
          apply_operating_airflows(unitary, symbolize(spec[:operating_airflows]), supply: 'SystemAirFlowRate', no_load: 'WhenNoCoolingorHeatingisNeeded', outdoor_air: true)
        end
        unitary
      end
    end
  end
end
