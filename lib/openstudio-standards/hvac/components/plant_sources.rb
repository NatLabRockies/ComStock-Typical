module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:PlantSource
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::PlantComponentTemperatureSource] the temperature source
      def self.build_plant_temperature_source(spec, context)
        source = OpenStudio::Model::PlantComponentTemperatureSource.new(context.model)
        checked(source).setTemperatureSpecificationType(spec[:temp_spec_type]) if spec[:temp_spec_type]
        temp = Quantities.resolve(spec, 'source_temp', :temperature)
        checked(source).setSourceTemperature(temp) unless temp.nil?
        # A named source schedule is a Schedule:Constant, because the ground-heat-exchanger EMS
        # actuates it as one. It is created here if the model does not already carry it.
        if spec[:source_temp_schedule_name]
          schedule = OpenstudioStandards::Schedules.create_schedule_constant(context.model, temp || 24.0,
                                                                            name: spec[:source_temp_schedule_name])
          checked(source).setSourceTemperatureSchedule(schedule)
        end
        source
      end

      # @param spec [Hash] a DistrictCooling / DistrictHeatingWater / DistrictHeatingSteam spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::ModelObject] the district plant object
      def self.build_district(spec, context)
        klass = case spec[:obj_type]
                when 'DistrictCooling' then OpenStudio::Model::DistrictCooling
                when 'DistrictHeatingWater' then OpenStudio::Model::DistrictHeatingWater
                when 'DistrictHeatingSteam' then OpenStudio::Model::DistrictHeatingSteam
                end
        apply_district_capacity(klass.new(context.model), spec)
      end

      # District steam on a steam loop, as the district hot water source that stands in for it on the
      # hot water equivalent of the loop. The EnergyPlus input takes DistrictHeating:Steam in its
      # place (see EnergyPlusObjects).
      #
      # @param spec [Hash] a DistrictHeatingSteam spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::DistrictHeatingWater] the stand-in, tagged
      def self.build_district_steam_stand_in(spec, context)
        object = apply_district_capacity(OpenStudio::Model::DistrictHeatingWater.new(context.model), spec)
        EnergyPlusObjects.tag_stand_in(object, 'DistrictHeating:Steam')
        object
      end

      # Give a district source its capacity, or autosize it.
      #
      # @param object [OpenStudio::Model::ModelObject] the district source
      # @param spec [Hash] its spec
      # @return [OpenStudio::Model::ModelObject] the district source
      def self.apply_district_capacity(object, spec)
        capacity = Quantities.resolve(spec, 'capacity', :capacity)
        if spec[:autosize] || capacity.nil?
          object.autosizeNominalCapacity
        else
          checked(object).setNominalCapacity(capacity)
        end
        object
      end
    end
  end
end
