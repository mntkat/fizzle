// Classes extending Lua classes (here a stand-in for Sunaba's, from LuaClasses.host.lua)
var Node := require("sunaba.Node");
var App := require("sunaba.App");

class Player extends Node {
	var health : Int = 100;
	constructor(name : String) {
		super(name);
	}
	func hurt(n : Int) : Int {
		health -= n;
		return health;
	}
	func describe() : String {
		return "Player " + super.describe() + ", health " + health;
	}
}

class Boss extends Player {
	func describe() : String {
		return "BOSS " + super.describe();
	}
}

class Main extends App {
	var greeting : String = "hi";
	func ready() {
		print("ready called by the host constructor: " + this.name + ", fields already set: " + greeting);
		var p := new Player("hero");
		p.addChild(Node.create("sword"));
		p.hurt(30);
		print(p.describe());
		var b : Node = new Boss("dragon");
		print(b.describe());
		print(p is Player, p is Node, b is Player, p is Boss, p is App);
		try {
			throw new Player("thrown");
		} catch (e : Node) {
			print("caught a Node: " + e.name);
		}
	}
}

new Main();
