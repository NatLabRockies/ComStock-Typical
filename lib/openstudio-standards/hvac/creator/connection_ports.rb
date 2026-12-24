module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:ConnectionPorts
    # Corrects the port numbers of the connections of a model from an older version of OpenStudio.
    #
    # A connection between two components stores the number of the field each is connected at. When a
    # version of OpenStudio takes a field out of an object or puts one in, its version translator moves
    # the fields of the object and leaves the number in the connection. Such a model reads and
    # simulates well, since that takes the fields of the objects. Inserting a component takes the
    # number, and connects the component to the wrong field: a boiler of a model from 2.9 ends up in a
    # circle with what was to replace it, both off the loop. Boilers and air loops from before 3.0,
    # two-speed DX coils from before 3.7 and energy recovery wheels from before 3.9 have such numbers.
    module ConnectionPorts
      extend CheckedSetters

      # The fields of a connection with an object it connects, and with the port on that object.
      ENDS = [[1, 2], [3, 4]].freeze

      # Correct every port number that is not that of the field which refers to the connection.
      #
      # @param model [OpenStudio::Model::Model] the model
      # @return [Integer] how many were corrected
      def self.correct(model)
        model.getObjectsByType('OS:Connection'.to_IddObjectType).sum do |connection|
          ENDS.count { |object_field, port_field| correct_end(connection, object_field, port_field) }
        end
      end

      # @return [Boolean] whether the number was wrong and is corrected
      def self.correct_end(connection, object_field, port_field)
        object = connection.getTarget(object_field)
        port = connection.getInt(port_field)
        return false if object.empty? || port.empty? || refers?(object.get, port.get, connection)

        fields = (0...object.get.numFields).select { |field| refers?(object.get, field, connection) }
        return false unless fields.size == 1

        checked(connection, stated: false).setInt(port_field, fields.first)
        true
      end
      private_class_method :correct_end

      def self.refers?(object, field, connection)
        target = object.getTarget(field)
        target.is_initialized && target.get.handle == connection.handle
      end
      private_class_method :refers?
    end
  end
end
