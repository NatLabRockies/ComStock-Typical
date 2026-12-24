module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:SpaceOutdoorAir
    # Changes the outdoor air spaces are to have: the DesignSpecificationOutdoorAir that sizing and
    # demand controlled ventilation read.
    #
    # Spaces share these objects, usually all those of a space type. A change is made to the object
    # itself when every space that uses it is changed. Otherwise the spaces that are changed get a
    # changed copy of their own, and the others keep what they have.
    module SpaceOutdoorAir
      extend CheckedSetters

      # The keys of the outdoor_air of a space.
      KEYS = %i[method per_person_cfm per_person_m3s per_area_cfm_per_ft2 per_area_m3s_per_m2 flow_cfm flow_m3s air_changes_per_hour schedule_name].freeze

      # Change the outdoor air of spaces.
      #
      # @param spaces [Array<OpenStudio::Model::Space>] the spaces
      # @param spec [Hash] the outdoor_air spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.change(spaces, spec, context)
        chosen = spaces.map { |space| space.handle.to_s }
        spaces.group_by { |space| space.designSpecificationOutdoorAir.then { |found| found.is_initialized ? found.get.handle.to_s : nil } }.each_value do |users|
          apply(own(users, chosen, context.model), spec, context)
        end
        nil
      end

      # The object that is the outdoor air of some spaces and of no space that is not changed.
      #
      # @param users [Array<OpenStudio::Model::Space>] the spaces to change that have one object between them
      # @param chosen [Array<String>] the handles of all the spaces to change
      # @param model [OpenStudio::Model::Model] the model
      # @return [OpenStudio::Model::DesignSpecificationOutdoorAir]
      def self.own(users, chosen, model)
        found = users.first.designSpecificationOutdoorAir
        if found.is_initialized
          handle = found.get.handle
          others = model.getSpaces.any? do |space|
            used = space.designSpecificationOutdoorAir
            used.is_initialized && used.get.handle == handle && !chosen.include?(space.handle.to_s)
          end
          return found.get unless others

          outdoor_air = found.get.clone(model).to_DesignSpecificationOutdoorAir.get
        else
          outdoor_air = OpenStudio::Model::DesignSpecificationOutdoorAir.new(model)
          outdoor_air.setName("#{users.first.nameString} Outdoor Air")
        end
        users.each { |space| checked(space, 'outdoor_air').setDesignSpecificationOutdoorAir(outdoor_air) }
        outdoor_air
      end
      private_class_method :own

      # @param outdoor_air [OpenStudio::Model::DesignSpecificationOutdoorAir] the object to change
      # @param spec [Hash] the outdoor_air spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      def self.apply(outdoor_air, spec, context)
        checked(outdoor_air, 'outdoor_air.method').setOutdoorAirMethod(spec[:method]) if spec[:method]
        per_person = Quantities.resolve(spec, 'per_person', :air_flow)
        checked(outdoor_air, 'outdoor_air.per_person').setOutdoorAirFlowperPerson(per_person) unless per_person.nil?
        per_area = Quantities.resolve(spec, 'per_area', :air_flow_per_area)
        checked(outdoor_air, 'outdoor_air.per_area').setOutdoorAirFlowperFloorArea(per_area) unless per_area.nil?
        flow = Quantities.resolve(spec, 'flow', :air_flow)
        checked(outdoor_air, 'outdoor_air.flow').setOutdoorAirFlowRate(flow) unless flow.nil?
        changes = spec[:air_changes_per_hour]
        checked(outdoor_air, 'outdoor_air.air_changes_per_hour').setOutdoorAirFlowAirChangesperHour(changes.to_f) unless changes.nil?
        checked(outdoor_air, 'outdoor_air.schedule_name').setOutdoorAirFlowRateFractionSchedule(context.schedule(spec[:schedule_name])) if spec[:schedule_name]
        nil
      end
      private_class_method :apply
    end
  end
end
