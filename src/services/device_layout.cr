require "json"
require "./device_model"

module App
  # Where the controls of a device go in the grid the manager shows them in.
  #
  # A bridge says where its controls are with semantic tags from Matter's
  # Common Position namespace: a row and a column number, or left, right, top,
  # bottom and middle. Without those the controls are laid out in order. An
  # arrangement made in the manager is stored, and replaces either.
  module DeviceLayout
    alias Device = DeviceModel::Device
    alias Cell = DeviceModel::Cell
    alias Layout = DeviceModel::Layout

    MAX_COLUMNS = 12
    MAX_ROWS    = 48
    # the most columns controls are laid out in when nothing says where they go
    AUTO_COLUMNS = 4

    class Invalid < Exception
    end

    # Where a control's tags say it is, each nil when they don't say
    private record Hint, row : Int32?, column : Int32?, anchored : Bool = false

    # An arrangement as the API takes and stores it
    struct Arrangement
      include JSON::Serializable
      getter columns : Int32
      getter cells : Array(Cell)

      def initialize(@columns, @cells)
      end
    end

    # The layout the device's own tags give its controls
    def self.arrange(controls : Array(Device)) : Layout
      ordered = controls.sort_by { |control| {number(control) || Int64::MAX, control.endpoint.to_i64} }
      hints = ordered.map { |control| {control, hint(control)} }

      if hints.any? { |(_, hint)| !hint.anchored && (hint.row || hint.column) }
        grid = Grid.new(hints.compact_map { |(_, hint)| hint.column }.max? || auto_columns(controls))
        place(grid, hints)
        grid.layout("tags")
      elsif hints.any? { |(_, hint)| hint.anchored }
        # left, middle and right are the columns of a three by three grid, and
        # top, middle and bottom its rows. The rows and columns nothing is in go.
        grid = Grid.new(3)
        place(grid, hints)
        grid.compact
        grid.layout("tags")
      else
        grid = Grid.new(auto_columns(controls))
        ordered.each { |control| grid.add(control.endpoint) }
        grid.layout("auto")
      end
    end

    # The stored arrangement of the device's controls, nil when there's none
    def self.stored(bridge_id : String, device : Device) : Arrangement?
      Setting[key(bridge_id, device)]?.try { |json| Arrangement.from_json(json) }
    rescue JSON::ParseException | JSON::SerializableError
      nil
    end

    # Stores an arrangement made in the manager. nil removes it, and the
    # device's own layout shows again.
    def self.store(bridge_id : String, device : Device, arrangement : Arrangement?) : Nil
      validate(device, arrangement) if arrangement
      Setting[key(bridge_id, device)] = arrangement.try(&.to_json)
    end

    # Replaces the layout of every device that has a stored arrangement
    def self.apply(bridge_id : String, devices : Array(Device)) : Nil
      devices.each do |device|
        next if device.controls.empty?
        arrangement = stored(bridge_id, device) || next
        device.layout = custom(device.controls, arrangement)
      end
    end

    # The layout an arrangement gives the controls. Controls it doesn't place,
    # such as ones a bridge update added, go in the cells that are free.
    def self.custom(controls : Array(Device), arrangement : Arrangement) : Layout
      grid = Grid.new(arrangement.columns.clamp(1, MAX_COLUMNS))
      known = controls.map(&.endpoint).to_set
      arrangement.cells.each do |cell|
        next if grid.placed?(cell.endpoint) || !known.includes?(cell.endpoint)
        next unless (1..MAX_ROWS).includes?(cell.row) && (1..grid.columns).includes?(cell.column)
        grid.put(cell.endpoint, cell.row, cell.column) if grid.free?(cell.row, cell.column)
      end
      controls.each { |control| grid.add(control.endpoint) unless grid.placed?(control.endpoint) }
      grid.layout("custom")
    end

    def self.validate(device : Device, arrangement : Arrangement) : Nil
      unless (1..MAX_COLUMNS).includes?(arrangement.columns)
        raise Invalid.new("columns must be between 1 and #{MAX_COLUMNS}")
      end
      known = device.controls.map(&.endpoint).to_set
      taken = Set({Int32, Int32}).new
      placed = Set(UInt16).new
      arrangement.cells.each do |cell|
        raise Invalid.new("#{device.name} has no control on endpoint #{cell.endpoint}") unless known.includes?(cell.endpoint)
        raise Invalid.new("endpoint #{cell.endpoint} is placed twice") unless placed.add?(cell.endpoint)
        unless (1..MAX_ROWS).includes?(cell.row) && (1..arrangement.columns).includes?(cell.column)
          raise Invalid.new("endpoint #{cell.endpoint} is outside the grid")
        end
        raise Invalid.new("row #{cell.row}, column #{cell.column} holds two controls") unless taken.add?({cell.row, cell.column})
      end
    end

    private def self.key(bridge_id : String, device : Device) : String
      "layout:#{bridge_id}:#{device.unique_id || device.endpoint}"
    end

    private def self.auto_columns(controls : Array(Device)) : Int32
      # a slider needs the width
      return 2 if controls.any?(&.level)
      controls.size.clamp(1, AUTO_COLUMNS)
    end

    # The control's number among others of its kind, from a Common Number tag
    private def self.number(control : Device) : Int64?
      control.tags.find(&.standard?(Ids::NAMESPACE_NUMBER)).try(&.tag)
    end

    private def self.hint(control : Device) : Hint
      row = column = nil
      anchored = false
      control.tags.each do |tag|
        next unless tag.standard?(Ids::NAMESPACE_POSITION)
        case tag.tag
        when Ids::POSITION_ROW    then row = tag.label.try(&.to_i?).try(&.clamp(1, MAX_ROWS)) || row
        when Ids::POSITION_COLUMN then column = tag.label.try(&.to_i?).try(&.clamp(1, MAX_COLUMNS)) || column
        when Ids::POSITION_LEFT   then column, anchored = 1, true
        when Ids::POSITION_RIGHT  then column, anchored = 3, true
        when Ids::POSITION_TOP    then row, anchored = 1, true
        when Ids::POSITION_BOTTOM then row, anchored = 3, true
        when Ids::POSITION_MIDDLE then anchored = true
        end
      end
      # in the middle of whichever way the tags don't say
      anchored ? Hint.new(row || 2, column || 2, true) : Hint.new(row, column)
    end

    # Controls that say exactly where they are go first, so one that only
    # says its row or column doesn't take another's cell
    private def self.place(grid : Grid, hints : Array({Device, Hint})) : Nil
      hints.each { |(control, hint)| grid.put_near(control.endpoint, hint.row.as(Int32), hint.column.as(Int32)) if hint.row && hint.column }
      hints.each do |(control, hint)|
        next if grid.placed?(control.endpoint)
        if row = hint.row
          grid.put_in_row(control.endpoint, row)
        elsif column = hint.column
          grid.put_in_column(control.endpoint, column)
        end
      end
      hints.each { |(control, _)| grid.add(control.endpoint) unless grid.placed?(control.endpoint) }
    end

    # The cells of a layout as they fill
    private class Grid
      getter columns : Int32

      def initialize(@columns : Int32)
        @cells = {} of {Int32, Int32} => UInt16
      end

      def free?(row : Int32, column : Int32) : Bool
        !@cells.has_key?({row, column})
      end

      def placed?(endpoint : UInt16) : Bool
        @cells.has_value?(endpoint)
      end

      def put(endpoint : UInt16, row : Int32, column : Int32) : Nil
        @columns = column if column > @columns
        @cells[{row, column}] = endpoint
      end

      # In the cell, or the first free one after it
      def put_near(endpoint : UInt16, row : Int32, column : Int32) : Nil
        @columns = column if column > @columns
        until free?(row, column)
          column += 1
          row, column = row + 1, 1 if column > @columns
        end
        put(endpoint, row, column)
      end

      def put_in_row(endpoint : UInt16, row : Int32) : Nil
        column = (1..@columns).find { |candidate| free?(row, candidate) } || @columns + 1
        put(endpoint, row, column)
      end

      def put_in_column(endpoint : UInt16, column : Int32) : Nil
        row = (1..).find! { |candidate| free?(candidate, column) }
        put(endpoint, row, column)
      end

      # In the first free cell, reading across then down
      def add(endpoint : UInt16) : Nil
        put_near(endpoint, 1, 1)
      end

      # Removes the rows and columns nothing is in
      def compact : Nil
        rows = @cells.keys.map(&.[0]).uniq!.sort!
        columns = @cells.keys.map(&.[1]).uniq!.sort!
        @cells = @cells.to_h { |(row, column), endpoint| { {rows.index!(row) + 1, columns.index!(column) + 1}, endpoint } }
        @columns = {columns.size, 1}.max
      end

      def layout(source : String) : Layout
        cells = @cells.map { |(row, column), endpoint| Cell.new(endpoint, row, column) }
        cells.sort_by! { |cell| {cell.row, cell.column} }
        Layout.new(source, @columns, cells.max_of?(&.row) || 1, cells)
      end
    end
  end
end
