type SchedulerOptions = {
	MaxThreads: number,
	AutoStart: boolean,
}

type TaskHandleOptions = {
	callback: () -> any,
	args: { any },
	scheduler: { any },
}

local ReusableThreads = {}

local function CreateThread(callback, ...)
	local t = table.remove(ReusableThreads)
	if t then
		task.spawn(t, callback, ...)
	else
		task.spawn(function(cb, ...)
			cb(...)
			while true do
				table.insert(ReusableThreads, coroutine.running())
				local args = { coroutine.yield() }
				args[1](unpack(args, 2))
			end
		end, callback, ...)
	end
end

local TaskHandle = {}
TaskHandle.__index = TaskHandle

local Scheduler = {}
Scheduler.__index = Scheduler

function Scheduler.new(options: SchedulerOptions?)
	local self = setmetatable({
		busy = false,
		tail = nil,
		head = nil,
		thread = nil,
		yielded = false,
		max_threads = options and options.MaxThreads or math.huge,
	}, Scheduler)

	if options and options.AutoStart then
		CreateThread(function()
			self:run()
		end)
	end

	return self
end

function Scheduler:spawn(callback, ...)
	local Handle = TaskHandle.new({
		callback = callback,
		args = { ... },
		scheduler = self,
	})

	local Head = self.head

	Handle.previous = Head

	if Head then
		Head.next = Handle
	else
		self.tail = Handle
	end
	self.head = Handle

	if self.yielded then
		self:_resume()
	end
	return Handle
end

function Scheduler:delay(seconds, callback, ...)
	local args = { ... }
	local Handle
	task.delay(seconds, function()
		Handle = self:spawn(callback, unpack(args))
	end)
	return Handle
end

function Scheduler:enqueue(callback, ...)
	local Handle = TaskHandle.new({
		callback = callback,
		args = { ... },
		scheduler = self,
	})

	Handle.next = self.tail
	if self.tail then
		self.tail.previous = Handle
	else
		self.head = Handle
	end
	Handle.previous = nil

	self.tail = Handle

	if self.yielded then
		self:_resume()
	end

	return Handle
end

function Scheduler:disconnectHandle(Handle)
	local next = Handle.next
	local previous = Handle.previous

	if previous then
		previous.next = next
	else
		self.tail = next
	end
	if next then
		next.previous = previous
	else
		self.head = previous
	end

	Handle.next = nil
	Handle.previous = nil
end

function Scheduler:_resume()
	if not self.thread then
		return
	end
	local status = coroutine.status(self.thread)
	if status == "suspended" then
		coroutine.resume(self.thread)
	elseif status == "dead" then
		CreateThread(Scheduler.run, self)
	end
end

function Scheduler:run()
	if self.busy then
		return
	end

	self.busy = true
	self.thread = coroutine.running()

	local running_threads = 0

	while self.busy do
		while running_threads < self.max_threads do
			local Handle = self.tail
			if not Handle then
				break
			end

			self:disconnectHandle(Handle)

			running_threads += 1

			CreateThread(function()
				Handle:run()
				running_threads -= 1
				if self.yielded then
					self:_resume()
				end
			end)
		end

		self.yielded = true
		coroutine.yield()
		self.yielded = false
	end

	self.busy = false
end

function Scheduler:stop()
	if not self.busy then
		return
	end
	self.busy = false
end

function Scheduler:cancel(Handle)
	return self:disconnectHandle(Handle)
end

function Scheduler:flush()
	local Handle = self.tail

	while Handle do
		local next = Handle.next

		CreateThread(Handle.run, Handle)
		self:disconnectHandle(Handle)

		Handle = next
	end
end

function Scheduler:isRunning()
	return self.busy == true
end

function Scheduler:getQueueSize()
	local size = 0
	local Handle = self.tail
	while Handle do
		size += 1
		Handle = Handle.next
	end

	return size
end

function TaskHandle.new(options: TaskHandleOptions?)
	local self = setmetatable({
		next = nil,
		scheduler = options and options.scheduler,
		callback = options and options.callback,
		args = options and options.args,
		complete = false,
		running = false,
		cancelled = false,
		previous = nil,
	}, TaskHandle)

	return self
end

function TaskHandle:cancel()
	if self.complete then
		return
	end

	if self.running then
		return
	end
	self.scheduler:disconnectHandle(self)
	self.cancelled = true
end

function TaskHandle:isPending()
	return self.complete == false and self.cancelled == false
end

function TaskHandle:isRunning()
	return self.running == true
end

function TaskHandle:isComplete()
	return self.complete == true
end

function TaskHandle:run()
	self.running = true
	local ok, res = pcall(self.callback, unpack(self.args))
	self.running = false
	self.complete = true

	if not ok then
		warn("Task err:", res)
	end
	return res
end


return Scheduler.new
