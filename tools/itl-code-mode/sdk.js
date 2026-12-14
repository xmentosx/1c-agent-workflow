(function (send, descriptor, program) {
    "use strict";
    const parse = JSON.parse, encode = JSON.stringify;
    const {methods, components, guide, routes} = parse(descriptor);
    function scope(target) {
        const api = Object.create(null);
        api.id = target.split("/")[1];
        for (const [category, method] of methods) {
            const group = api[category] ?? (api[category] = Object.create(null));
            group[method] = async (args = {}, {returnImages = false} = {}) => {
                const reply = parse(await send(encode({target, category, method, args, returnImages})));
                if (reply.error) throw new Error(reply.error);
                return reply.value;
            };
        }
        return api;
    }
    const itl = scope("");
    itl.component = id => scope("component/" + id);
    itl.project = {components: () => (components || []).map(itl.component)};
    const products = guide?.products || {}, areas = guide?.areas || {}, bindings = guide?.components || {};
    const lookup = (table, id) => table && Object.prototype.hasOwnProperty.call(table, id) ? table[id] : undefined;
    function product(id) {
        const p = lookup(products, id);
        if (!p) throw new Error("Unknown product. Use itl.products.list()");
        return {id, ...parse(encode(p))};
    }
    function applicability(area, id) {
        const cid = id.startsWith("component/") && id.slice(10);
        if (cid) id = lookup(bindings, cid)?.product;
        product(id);
        const info = lookup(areas, area);
        if (!info) return {status:"unknown", reason:"area-not-in-guide"};
        const scoped = cid && lookup(info.components, cid);
        return {area, product:id, title:info.title, limitations:info.limitations, memoryHome:info.memoryHome,
            status:scoped?.status || lookup(info.products, id) || "not-applicable", reason:scoped?.reason};
    }
    itl.products = {
        list: () => Object.keys(products).sort().map(id => ({id, name:products[id].name})),
        components: () => parse(encode(bindings)),
        routes: () => parse(encode(routes || [])),
        describe: id => ({...product(id), areas:Object.keys(areas).filter(a => lookup(areas[a].products,id)).sort()}),
        relations: id => parse(encode(product(id).relations)),
        applicability,
        compare: (a,b) => {
            product(a); product(b);
            return Object.keys(areas).sort().flatMap(area => {
                const left = applicability(area,a).status, right = applicability(area,b).status;
                return left === right ? [] : [{area, left, right}];
            });
        }
    };
    itl.environment = id => scope("environment/" + id);
    itl.catalog = {config: id => scope("reference/" + id)};
    itl.shared = id => scope("shared/" + id);
    // Construct outside the closure's lexical scope. Only the SDK is an argument.
    const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
    return new AsyncFunction("itl", '"use strict";\n' + program)(itl)
        .then(value => encode({value: value === undefined ? null : value}));
})
