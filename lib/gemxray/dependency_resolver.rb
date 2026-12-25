# frozen_string_literal: true

require "set"

module GemXray
  class DependencyResolver
    def initialize(dependency_tree)
      @dependency_tree = dependency_tree
    end

    def dependencies_of(gem_name)
      Array(dependency_tree[gem_name]).map(&:name)
    end

    # The given gems with all that they install, directly or through others.
    def installed_by(gem_names)
      installed = Set.new(gem_names)
      queue = gem_names.dup
      dependencies_of(queue.shift).each { |name| queue << name if installed.add?(name) } until queue.empty?
      installed
    end

    # Maps the gems that depend on this one to the versions they allow.
    def requirements_on(gem_name)
      dependency_tree.filter_map do |parent, edges|
        edge = edges.find { |dependency| dependency.name == gem_name }
        [parent, edge.requirement] if edge&.requirement
      end.to_h
    end

    # The shortest way from any of the roots to the target. The order of the roots settles a tie.
    def find_parent(target:, roots:, max_depth:)
      starts = roots - [target]
      visited = Set.new(starts)
      queue = starts.map { |root| [[root], []] }

      until queue.empty?
        path, edges = queue.shift
        next if edges.length >= max_depth

        Array(dependency_tree[path.last]).each do |edge|
          found = { gems: path + [edge.name], edges: edges + [edge] }
          return found if edge.name == target

          queue << found.values if visited.add?(edge.name)
        end
      end

      nil
    end

    private

    attr_reader :dependency_tree
  end
end
