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
        fan_operation = spec[:fan_operation] || {}
        checked(unitary).setFanPlacement(fan_operation[:placement]) if fan_operation[:placement]
        checked(unitary).setSupplyAirFanOperatingModeSchedule(context.schedule(fan_operation[:op_mode_sch_name])) if fan_operation[:op_mode_sch_name]
        checked(unitary).setControllingZoneorThermostatLocation(context.zone(spec[:control_zone_name])) if spec[:control_zone_name]
        max_supply = Quantities.resolve(spec, 'max_supply_air_temp', :temperature)
        checked(unitary).setMaximumSupplyAirTemperature(max_supply) unless max_supply.nil?
        supplemental_max_oat = Quantities.resolve(spec, 'supplemental_max_oat', :temperature)
        checked(unitary).setMaximumOutdoorDryBulbTemperatureforSupplementalHeaterOperation(supplemental_max_oat) unless supplemental_max_oat.nil?
        apply_operating_airflows(unitary, spec[:operating_airflows]) if spec[:operating_airflows]
        unitary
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

      # Apply the operating airflows to a unitary system from the spec sub-object.
      #
      # @param unitary [OpenStudio::Model::AirLoopHVACUnitarySystem] the unitary system
      # @param airflows [Hash] the operating_airflows spec
      # @return [void]
      def self.apply_operating_airflows(unitary, airflows)
        # +autosize+ sizes all three operating airflows from the design run. Left off, an airflow the
        # spec does not give keeps the unitary's 'None' method, which is a different system: it
        # supplies no air in that operating mode rather than its design flow.
        cooling = Quantities.resolve(airflows, 'cooling', :air_flow)
        if cooling.nil?
          unitary.autosizeSupplyAirFlowRateDuringCoolingOperation if airflows[:autosize]
        else
          checked(unitary).setSupplyAirFlowRateDuringCoolingOperation(cooling)
        end
        heating = Quantities.resolve(airflows, 'heating', :air_flow)
        if heating.nil?
          unitary.autosizeSupplyAirFlowRateDuringHeatingOperation if airflows[:autosize]
        else
          checked(unitary).setSupplyAirFlowRateDuringHeatingOperation(heating)
        end
        no_load = Quantities.resolve(airflows, 'no_load', :air_flow)
        if no_load.nil?
          unitary.autosizeSupplyAirFlowRateWhenNoCoolingorHeatingisRequired if airflows[:autosize]
        else
          checked(unitary).setSupplyAirFlowRateWhenNoCoolingorHeatingisRequired(no_load)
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
        unitary
      end
    end
  end
end
