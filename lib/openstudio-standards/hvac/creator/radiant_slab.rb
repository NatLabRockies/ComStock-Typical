module OpenstudioStandards
  # The HVAC module provides methods create, modify, and get information about HVAC systems in the model
  module HVAC
    # @!group Creator:RadiantSlab
    # Gives a zone's floors or ceilings the internal-source constructions a hydronic radiant system
    # works through.
    #
    # EnergyPlus puts the heat of the tubes between two layers of a Construction:InternalSource, and
    # OpenStudio connects a radiant system to the surfaces of its zone that have one. The +slab+ of a
    # radiant system says, by what is on the other side of the surface, whether that construction is
    # a new slab, the surface's own construction with tubes put in its concrete, or neither.
    module RadiantSlab
      extend CheckedSetters

      # What a surface can face, as the keys of +slab+, and what can be done with it.
      BOUNDARIES = %i[ground exposed interior].freeze
      TREATMENTS = %w[new existing none].freeze

      # A new slab: 5 in. of concrete with the tubes 1.5 in. below the face the room is on.
      CONCRETE_THICKNESS_M = 0.127
      DEFAULT_TUBE_DEPTH_MM = 38.1
      DEFAULT_TUBE_SPACING_MM = 228.6

      # The insulation of a new slab, by ASHRAE climate zone number: the inches under a slab on grade.
      # An exposed floor gets an inch more, and a roof twice what an exposed floor gets.
      GROUND_INSULATION_IN = { 0 => 2, 1 => 2, 2 => 2, 3 => 3, 4 => 4, 5 => 4, 6 => 4, 7 => 5, 8 => 5 }.freeze
      DEFAULT_GROUND_INSULATION_IN = 4

      # Carpet tile over a radiant slab when +include_carpet+ gives no thickness: 1/4 in.
      DEFAULT_CARPET_THICKNESS_MM = 6.35

      # What a concrete layer is, among the layers of a construction. Other massive layers, such as
      # soil or brick, take no tubes, and neither do the thin and conductive ones, such as a metal deck,
      # with which EnergyPlus cannot calculate a construction that has a heat source in it.
      CONCRETE_DENSITY_KG_M3 = 1200.0
      CONCRETE_CONDUCTIVITY_W_MK = (0.3..5.0).freeze
      CONCRETE_MIN_THICKNESS_M = 0.05

      # The settings of a radiant system's slab, in meters.
      Settings = Struct.new(:ceiling, :treatments, :tube_depth, :tube_spacing, :ground_insulation, :exposed_insulation, :carpet, keyword_init: true)

      # Give the radiant surfaces of a zone, and the surfaces on their other side, their constructions.
      #
      # @param zone [OpenStudio::Model::ThermalZone] the zone, with the radiant system in it
      # @param radiant [OpenStudio::Model::ZoneHVACLowTempRadiantVarFlow] the radiant system
      # @param spec [Hash] the radiant spec
      # @param context [OpenstudioStandards::HVAC::BuildContext] the build context
      # @return [void]
      # @raise [ArgumentError] when a surface is another radiant system's already, or has no concrete
      #   to put tubes in
      def self.apply(zone, radiant, spec, context)
        label = "ZoneHVACLowTempRadiantVarFlow '#{radiant.name}'"
        settings = settings(spec, context.model, label)
        type = settings.ceiling ? 'RoofCeiling' : 'Floor'
        surfaces = zone.spaces.sort_by(&:nameString).flat_map { |space| space.surfaces.select { |surface| surface.surfaceType == type }.sort_by(&:nameString) }
        surfaces.each do |surface|
          treatment = settings.treatments.fetch(boundary(surface))
          next if treatment == 'none' || (treatment == 'existing' && internal_source?(surface))

          check_unclaimed(surface, radiant, label)
          layers = treatment == 'new' ? new_layers(surface, settings, context.model) : converted_layers(surface, settings, context.model, label)
          assign(surface, layers, settings, context)
        end
        return nil if surfaces.any? { |surface| internal_source?(surface) }

        context.warn("#{label}: zone '#{zone.name}' has no #{settings.ceiling ? 'ceiling' : 'floor'} with a radiant slab, so the system has no surface to work through")
        nil
      end

      # Read the slab of a radiant spec. Every setting is read, whichever surfaces the zone has, so one
      # spec can be given to many zones.
      #
      # @param spec [Hash] the radiant spec
      # @param model [OpenStudio::Model::Model] the model, for its climate zone
      # @param label [String] the radiant system, for messages
      # @return [Settings]
      # @raise [ArgumentError] on a setting out of range, or one for a new slab where there is none
      def self.settings(spec, model, label)
        slab = spec[:slab] || {}
        ceiling = spec[:radiant_type] == 'ceiling'
        treatments = BOUNDARIES.to_h do |boundary|
          treatment = slab[boundary] || 'new'
          raise ArgumentError, "#{label}: slab.#{boundary} '#{treatment}' is not one of #{TREATMENTS.join(', ')}" unless TREATMENTS.include?(treatment)

          [boundary, treatment]
        end
        ground = Quantities.resolve(slab, 'ground_insulation', :thickness)
        exposed = Quantities.resolve(slab, 'exposed_insulation', :thickness)
        carpet = carpet_thickness_mm(spec)
        { ground_insulation: [ground, :ground], exposed_insulation: [exposed, :exposed] }.each do |key, (value, boundary)|
          next if value.nil?
          raise ArgumentError, "#{label}: slab.#{key} is negative" if value.negative?

          treatment = treatments[boundary]
          raise ArgumentError, "#{label}: slab.#{key} is for a new slab, and slab.#{boundary} is '#{treatment}'" unless treatment == 'new'
        end
        raise ArgumentError, "#{label}: include_carpet is for a new slab, and slab has none" if carpet && !treatments.value?('new')

        depth = Quantities.resolve(slab, 'tube_depth', :thickness, default: DEFAULT_TUBE_DEPTH_MM)
        spacing = Quantities.resolve(slab, 'tube_spacing', :thickness, default: DEFAULT_TUBE_SPACING_MM)
        raise ArgumentError, "#{label}: slab.tube_depth and slab.tube_spacing have to be more than 0" unless depth.positive? && spacing.positive?
        if treatments.value?('new') && depth / 1000.0 >= CONCRETE_THICKNESS_M
          raise ArgumentError, "#{label}: slab.tube_depth #{depth.round(1)} mm is not inside the #{(CONCRETE_THICKNESS_M * 1000).round} mm of concrete of a new slab"
        end

        default_in = default_ground_insulation_in(model)
        Settings.new(ceiling: ceiling, treatments: treatments, tube_depth: depth / 1000.0, tube_spacing: spacing / 1000.0,
                     ground_insulation: (ground || (default_in * 25.4)) / 1000.0,
                     exposed_insulation: (exposed || (exposed_insulation_in(default_in, ceiling) * 25.4)) / 1000.0,
                     carpet: carpet && (carpet / 1000.0))
      end
      private_class_method :settings

      # @param model [OpenStudio::Model::Model] the model
      # @return [Numeric] the insulation under a new slab on grade in the model's climate zone (in.)
      def self.default_ground_insulation_in(model)
        GROUND_INSULATION_IN.fetch(OpenstudioStandards::Weather.model_get_ashrae_climate_zone_number(model), DEFAULT_GROUND_INSULATION_IN)
      end

      # @param ground_in [Numeric] the insulation under a slab on grade (in.)
      # @param ceiling [Boolean] whether the exposed slab is a roof
      # @return [Numeric] the insulation outside an exposed slab (in.)
      def self.exposed_insulation_in(ground_in, ceiling)
        (ground_in + 1) * (ceiling ? 2 : 1)
      end

      # @param spec [Hash] the radiant spec
      # @return [Double, nil] the carpet thickness (mm), or nil when a new slab has no carpet
      def self.carpet_thickness_mm(spec)
        return nil unless spec[:include_carpet]

        Quantities.resolve(spec, 'carpet_thickness', :thickness, default: DEFAULT_CARPET_THICKNESS_MM)
      end
      private_class_method :carpet_thickness_mm

      # @param surface [OpenStudio::Model::Surface] the surface
      # @return [Symbol] what it faces, one of {BOUNDARIES}
      def self.boundary(surface)
        condition = surface.outsideBoundaryCondition
        return :ground if condition.start_with?('Ground') || condition == 'Foundation'

        condition == 'Outdoors' ? :exposed : :interior
      end
      private_class_method :boundary

      # @return [Boolean] whether the surface's construction has a heat source in it
      def self.internal_source?(surface)
        surface.construction.is_initialized && surface.construction.get.to_ConstructionWithInternalSource.is_initialized
      end
      private_class_method :internal_source?

      # Refuse a slab another radiant system works through already: from the same room, or from the
      # other side. EnergyPlus gives the tubes in a slab to one system.
      def self.check_unclaimed(surface, radiant, label)
        sides = [surface] + (surface.adjacentSurface.is_initialized ? [surface.adjacentSurface.get] : [])
        sides.each do |side|
          zone = side.space.is_initialized ? side.space.get.thermalZone : nil
          next if zone.nil? || zone.empty?

          other = zone.get.equipment.find { |equipment| equipment.handle != radiant.handle && radiant_surface_types(equipment).include?(side.surfaceType) }
          next if other.nil?

          raise ArgumentError, "#{label}: the slab of surface '#{surface.name}' is that of radiant system '#{other.name}' in zone '#{zone.get.name}' already, " \
                               'and the tubes in a slab are of one system'
        end
      end
      private_class_method :check_unclaimed

      # The surface types a piece of zone equipment heats or cools through, when it is a radiant system.
      def self.radiant_surface_types(equipment)
        system = [equipment.to_ZoneHVACLowTempRadiantVarFlow, equipment.to_ZoneHVACLowTempRadiantConstFlow,
                  equipment.to_ZoneHVACLowTemperatureRadiantElectric].find(&:is_initialized)
        return [] if system.nil?

        type = system.get.radiantSurfaceType
        type = type.get if type.respond_to?(:is_initialized) && type.is_initialized
        case type.to_s
        when 'Floors' then ['Floor']
        when 'Ceilings' then ['RoofCeiling']
        when 'CeilingsandFloors', 'CeilingsAndFloors' then %w[Floor RoofCeiling]
        when 'AllSurfaces' then %w[Floor RoofCeiling Wall]
        else []
        end
      end
      private_class_method :radiant_surface_types

      # The layers of a construction from outside to inside, the number of the layer the tubes are
      # after, the number of the layer after which EnergyPlus is asked for the temperature (what a
      # system with SurfaceInteriorTemperature controls to), and the construction's name.
      Layers = Struct.new(:materials, :source_after, :temperature_after, :name, keyword_init: true) do
        # @return [Layers] the same construction as the surface on its other side has it
        def reversed
          count = materials.size
          self.class.new(materials: materials.reverse, source_after: count - source_after, temperature_after: count - temperature_after, name: "#{name} Reversed")
        end
      end

      # A new slab: insulation outside, the concrete, and carpet on the side of the floor.
      def self.new_layers(surface, settings, model)
        boundary = boundary(surface)
        insulation = { ground: settings.ground_insulation, exposed: settings.exposed_insulation }.fetch(boundary, 0.0)
        outside = []
        outside << roof_membrane(model) if boundary == :exposed && settings.ceiling
        outside << insulation_material(model, insulation) if insulation.positive?
        carpet = settings.carpet && carpet_material(model, settings.carpet)
        # the carpet over a ceiling is on the floor above it, which a roof does not have
        carpet = nil if settings.ceiling && boundary != :interior
        outside << carpet if carpet && settings.ceiling
        concrete = [CONCRETE_THICKNESS_M - settings.tube_depth, settings.tube_depth].map { |thickness| concrete_material(model, thickness) }
        inside = carpet && !settings.ceiling ? [carpet] : []

        source_after = outside.size + 1
        parts = ["Creator Radiant #{boundary.capitalize} #{settings.ceiling ? 'Ceiling' : 'Floor'}", tubes(settings.tube_depth, settings)]
        parts << "Insulation #{inches(insulation)}" if insulation.positive?
        parts << "Carpet #{inches(settings.carpet)}" if carpet
        # under a carpet, the temperature of an insulated slab is that of its top
        temperature_after = inside.any? && boundary != :interior ? source_after + 1 : source_after
        Layers.new(materials: outside + concrete + inside, source_after: source_after, temperature_after: temperature_after, name: parts.join(' - '))
      end
      private_class_method :new_layers

      # The layers of the surface's own construction, with its concrete divided where the tubes are. Its
      # thermal resistance and mass stay what they were.
      #
      # @raise [ArgumentError] when the construction is not made of layers or none of them is concrete
      def self.converted_layers(surface, settings, model, label)
        refuse = lambda do |reason|
          raise ArgumentError, "#{label}: slab.#{boundary(surface)} is 'existing', and #{reason}, so there is nowhere to put the tubes on surface " \
                               "'#{surface.name}'. Use 'new' for a new slab, or 'none' to leave the surface as it is"
        end
        refuse.call('the surface has no construction') if surface.construction.empty?
        construction = surface.construction.get
        layered = construction.to_LayeredConstruction
        refuse.call("construction '#{construction.name}' (#{construction.iddObjectType.valueName.sub(/\AOS_/, '')}) is not made of layers") if layered.empty?

        materials = layered.get.layers.to_a.dup
        index = materials.rindex { |material| concrete?(material) }
        if index.nil?
          refuse.call("construction '#{construction.name}' has no layer of concrete #{(CONCRETE_MIN_THICKNESS_M * 1000).round} mm thick or more " \
                      "(#{materials.map(&:nameString).join('; ')})")
        end

        concrete = materials[index].to_StandardOpaqueMaterial.get
        # in a thin topping slab the tubes are in the middle
        depth = [settings.tube_depth, concrete.thickness / 2].min
        divided = [concrete.thickness - depth, depth].map { |thickness| cut(model, concrete, thickness) }
        materials[index, 1] = divided
        Layers.new(materials: materials, source_after: index + 1, temperature_after: index + 1,
                   name: "#{construction.name} - Radiant #{tubes(depth, settings)}")
      end
      private_class_method :converted_layers

      def self.concrete?(material)
        opaque = material.to_StandardOpaqueMaterial
        return false if opaque.empty?

        layer = opaque.get
        layer.density >= CONCRETE_DENSITY_KG_M3 && CONCRETE_CONDUCTIVITY_W_MK.cover?(layer.conductivity) && layer.thickness >= CONCRETE_MIN_THICKNESS_M
      end
      private_class_method :concrete?

      # Put a construction on a surface, and its reverse on the surface on the other side.
      def self.assign(surface, layers, settings, context)
        model = context.model
        # EnergyPlus takes no F-factor floor with an internal source: the slab's own layers and the
        # ground temperature under them take its place
        checked(surface).setOutsideBoundaryCondition('Ground') if surface.outsideBoundaryCondition == 'GroundFCfactorMethod'
        note_ground_temperatures(context) if surface.outsideBoundaryCondition == 'Ground'
        note_adiabatic(context) if surface.outsideBoundaryCondition == 'Adiabatic'
        checked(surface).setConstruction(construction(model, layers, settings.tube_spacing))
        return unless surface.adjacentSurface.is_initialized

        checked(surface.adjacentSurface.get).setConstruction(construction(model, layers.reversed, settings.tube_spacing))
      end
      private_class_method :assign

      # Say once that EnergyPlus will use its own ground temperature. That is no fault of the spec, so it
      # is logged, and a strict build does not refuse it.
      def self.note_ground_temperatures(context)
        return if context.shared_settings['radiant.ground_temperatures'] || context.model.getOptionalSiteGroundTemperatureBuildingSurface.is_initialized

        context.shared_settings['radiant.ground_temperatures'] = true
        OpenStudio.logFree(OpenStudio::Warn, BuildContext::LOG_CHANNEL,
                           'The model has radiant slabs on the ground and no Site:GroundTemperature:BuildingSurface, so EnergyPlus keeps the ground under ' \
                           'them at 18 C all year. Give the model the temperatures under its building for a better estimate of what the slabs lose')
      end
      private_class_method :note_ground_temperatures

      # Say once that a slab in an adiabatic surface loses heat. EnergyPlus gives the back of such a
      # surface the temperature of its front, so heat from the tubes leaves through the back too.
      def self.note_adiabatic(context)
        return if context.shared_settings['radiant.adiabatic']

        context.shared_settings['radiant.adiabatic'] = true
        OpenStudio.logFree(OpenStudio::Warn, BuildContext::LOG_CHANNEL,
                           'The model has radiant slabs in adiabatic surfaces. EnergyPlus gives the back of an adiabatic surface the temperature of its front, so ' \
                           'part of the heat from the tubes leaves the building through it, most of it under carpet. Match the surfaces of the two spaces to avoid that')
      end
      private_class_method :note_adiabatic

      # A construction, made once for all the surfaces it is on.
      def self.construction(model, layers, spacing)
        existing = model.getConstructionWithInternalSourceByName(layers.name)
        return existing.get if existing.is_initialized

        materials = OpenStudio::Model::MaterialVector.new
        layers.materials.each { |material| materials << material }
        construction = OpenStudio::Model::ConstructionWithInternalSource.new(model)
        checked(construction).setLayers(materials)
        construction.setName(layers.name)
        checked(construction).setSourcePresentAfterLayerNumber(layers.source_after)
        checked(construction).setTemperatureCalculationRequestedAfterLayerNumber(layers.temperature_after)
        checked(construction).setTubeSpacing(spacing)
        construction
      end
      private_class_method :construction

      # @return [String] where the tubes are, for a construction's name
      def self.tubes(depth, settings)
        "Tubes #{inches(depth)} Deep #{inches(settings.tube_spacing)} Apart"
      end
      private_class_method :tubes

      # @return [String] a length in meters as inches, for a name
      def self.inches(meters)
        "#{(meters / 0.0254).round(2).to_s.delete_suffix('.0')}in"
      end
      private_class_method :inches

      # A layer of a concrete, of another thickness.
      def self.cut(model, concrete, thickness)
        material(model, "#{concrete.name} #{inches(thickness)}") do
          layer = concrete.clone(model).to_StandardOpaqueMaterial.get
          checked(layer).setThickness(thickness)
          layer
        end
      end
      private_class_method :cut

      def self.concrete_material(model, thickness)
        material(model, "Creator Radiant Concrete #{inches(thickness)}") do
          OpenStudio::Model::StandardOpaqueMaterial.new(model, 'MediumRough', thickness, 2.31, 2322.0, 832.0)
        end
      end
      private_class_method :concrete_material

      def self.insulation_material(model, thickness)
        material(model, "Creator Radiant Insulation #{inches(thickness)}") do
          OpenStudio::Model::StandardOpaqueMaterial.new(model, 'Rough', thickness, 0.02, 56.06, 1210.0)
        end
      end
      private_class_method :insulation_material

      def self.carpet_material(model, thickness)
        material(model, "Creator Radiant Carpet Tile #{inches(thickness)}") do
          carpet = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'MediumRough', thickness, 0.06, 288.0, 1380.0)
          absorptances(carpet, 0.9, 0.7, 0.8)
        end
      end
      private_class_method :carpet_material

      def self.roof_membrane(model)
        material(model, 'Roof Membrane - Highly Reflective') do
          membrane = OpenStudio::Model::StandardOpaqueMaterial.new(model, 'VeryRough', 0.0095, 0.16, 1121.29, 1460.0)
          absorptances(membrane, 0.75, 0.45, 0.7)
        end
      end
      private_class_method :roof_membrane

      def self.absorptances(material, thermal, solar, visible)
        checked(material).setThermalAbsorptance(thermal)
        checked(material).setSolarAbsorptance(solar)
        checked(material).setVisibleAbsorptance(visible)
        material
      end
      private_class_method :absorptances

      # A material, made by the block when the model has none of the name.
      def self.material(model, name)
        existing = model.getStandardOpaqueMaterialByName(name)
        return existing.get if existing.is_initialized

        made = yield
        made.setName(name)
        made
      end
      private_class_method :material
    end
  end
end
