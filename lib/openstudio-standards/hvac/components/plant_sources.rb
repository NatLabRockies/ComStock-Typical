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

      # A borefield. Its size, its properties and its g-functions are those of a design made elsewhere.
      #
      # @param spec [Hash] a GroundHeatExchangerVertical spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [OpenStudio::Model::GroundHeatExchangerVertical] the ground heat exchanger
      def self.build_ground_heat_exchanger_vertical(spec, context)
        ghx = OpenStudio::Model::GroundHeatExchangerVertical.new(context.model)
        flow = Quantities.resolve(spec, 'design_flow', :water_flow)
        checked(ghx).setDesignFlowRate(flow) unless flow.nil?
        checked(ghx).setNumberofBoreHoles(spec[:num_boreholes]) if spec[:num_boreholes]
        length = Quantities.resolve(spec, 'borehole_length', :length)
        checked(ghx).setBoreHoleLength(length) unless length.nil?
        checked(ghx).setGroundThermalConductivity(spec[:ground_conductivity_w_per_mk]) if spec[:ground_conductivity_w_per_mk]
        checked(ghx).setGroundThermalHeatCapacity(spec[:ground_heat_capacity_j_per_m3k]) if spec[:ground_heat_capacity_j_per_m3k]
        checked(ghx).setGroutThermalConductivity(spec[:grout_conductivity_w_per_mk]) if spec[:grout_conductivity_w_per_mk]
        checked(ghx).setPipeThermalConductivity(spec[:pipe_conductivity_w_per_mk]) if spec[:pipe_conductivity_w_per_mk]
        { 'pipe_outer_diameter' => :setPipeOutDiameter, 'pipe_thickness' => :setPipeThickness, 'u_tube_distance' => :setUTubeDistance }.each do |key, setter|
          value = Quantities.resolve(spec, key, :diameter)
          checked(ghx, key).public_send(setter, value) unless value.nil?
        end
        apply_undisturbed_ground_temperature(ghx, spec)
        apply_g_functions(ghx, spec)
        ghx
      end

      # The ground temperature is in two places: a field of the object, which EnergyPlus no longer reads, and
      # the average of the undisturbed ground temperature model, which it does.
      #
      # @param ghx [OpenStudio::Model::GroundHeatExchangerVertical] the ground heat exchanger
      # @param spec [Hash] its spec
      # @return [void]
      # @raise [ArgumentError] when its undisturbed ground temperature model has no average temperature
      def self.apply_undisturbed_ground_temperature(ghx, spec)
        temperature = Quantities.resolve(spec, 'ground_temp', :temperature)
        return if temperature.nil?

        checked(ghx).setGroundTemperature(temperature)
        ground = ghx.undisturbedGroundTemperatureModel.to_SiteGroundTemperatureUndisturbedKusudaAchenbach
        raise ArgumentError, "ground heat exchanger '#{spec[:name]}': its undisturbed ground temperature model takes no ground_temp" if ground.empty?

        checked(ground.get, 'ground_temp').setAverageSoilSurfaceTemperature(temperature)
        nil
      end

      # @param ghx [OpenStudio::Model::GroundHeatExchangerVertical] the ground heat exchanger
      # @param spec [Hash] its spec, with +g_functions+ as pairs of ln(t/ts) and the g-function there
      # @return [void]
      # @raise [ArgumentError] when there is none, when an entry is not a pair, or when there are more than OpenStudio takes
      def self.apply_g_functions(ghx, spec)
        checked(ghx).setGFunctionReferenceRatio(spec[:g_function_reference_ratio]) if spec[:g_function_reference_ratio]
        return if spec[:g_functions].nil?

        raise ArgumentError, "ground heat exchanger '#{spec[:name]}': g_functions is empty" if spec[:g_functions].empty?

        # in the place of the ones the constructor gives
        ghx.removeAllGFunctions
        spec[:g_functions].each_with_index do |pair, index|
          raise ArgumentError, "ground heat exchanger '#{spec[:name]}': g_functions has #{pair.inspect}, which is not a pair of ln(t/ts) and a value" unless pair.is_a?(Array) && pair.size == 2

          begin
            checked(ghx, 'g_functions').addGFunction(*pair.map(&:to_f))
          rescue RuntimeError
            raise ArgumentError, "ground heat exchanger '#{spec[:name]}': g_functions has #{spec[:g_functions].size} pairs, and OpenStudio takes no more than #{index}"
          end
        end
        nil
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
