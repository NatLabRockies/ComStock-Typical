module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Component:Humidifier
    # Creator factory builders (see creator/component_factory.rb): each builds the object from a
    # component spec and returns it disconnected.
    module ComponentFactory
      # @return [OpenStudio::Model::HumidifierSteamElectric] the humidifier (rated capacity and power
      #   autosized when not given; a new humidifier autosizes capacity but not power by default)
      def self.build_humidifier_steam_electric(spec, context)
        humidifier = OpenStudio::Model::HumidifierSteamElectric.new(context.model)
        if spec[:rated_capacity_m3s]
          checked(humidifier).setRatedCapacity(spec[:rated_capacity_m3s])
        else
          humidifier.autosizeRatedCapacity
        end
        if spec[:rated_power_w]
          checked(humidifier).setRatedPower(spec[:rated_power_w])
        else
          humidifier.autosizeRatedPower
        end
        humidifier
      end
    end
  end
end
