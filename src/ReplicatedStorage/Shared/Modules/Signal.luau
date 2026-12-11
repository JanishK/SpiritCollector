--!strict
--[[
	Signal
	A small event object for communication between modules on the same machine
	(service to service, or controller to controller). Never crosses the network.

	Each handler runs in its own thread, so a handler that errors or yields
	cannot break the code that fired the signal or the other handlers.
]]

export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
}

export type Signal = {
	Connect: (self: Signal, handler: (...any) -> ()) -> Connection,
	Once: (self: Signal, handler: (...any) -> ()) -> Connection,
	Fire: (self: Signal, ...any) -> (),
	Wait: (self: Signal) -> ...any,
	DisconnectAll: (self: Signal) -> (),
}

local Signal = {}
Signal.__index = Signal

type SignalInternal = Signal & {
	_handlers: { [Connection]: (...any) -> () },
}

function Signal.new(): Signal
	local self = setmetatable({
		_handlers = {},
	}, Signal)
	return (self :: any) :: Signal
end

function Signal.Connect(self: SignalInternal, handler: (...any) -> ()): Connection
	local handlers = self._handlers
	local connection = { Connected = true } :: Connection
	function connection.Disconnect(conn: Connection)
		if conn.Connected then
			conn.Connected = false
			handlers[conn] = nil
		end
	end
	handlers[connection] = handler
	return connection
end

function Signal.Once(self: SignalInternal, handler: (...any) -> ()): Connection
	local connection: Connection
	connection = Signal.Connect(self, function(...)
		connection:Disconnect()
		handler(...)
	end)
	return connection
end

function Signal.Fire(self: SignalInternal, ...: any)
	for connection, handler in self._handlers do
		if connection.Connected then
			task.spawn(handler, ...)
		end
	end
end

function Signal.Wait(self: SignalInternal): ...any
	local thread = coroutine.running()
	Signal.Once(self, function(...)
		task.spawn(thread, ...)
	end)
	return coroutine.yield()
end

function Signal.DisconnectAll(self: SignalInternal)
	for connection in self._handlers do
		connection.Connected = false
	end
	table.clear(self._handlers)
end

return Signal
