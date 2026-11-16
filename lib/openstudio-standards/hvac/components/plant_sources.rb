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
        object = klass.new(context.model)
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
