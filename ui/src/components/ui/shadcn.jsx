import * as React from "react"

import { Slot } from "@radix-ui/react-slot"
import * as SwitchPrimitive from "@radix-ui/react-switch"
import * as TabsPrimitive from "@radix-ui/react-tabs"
import { cva } from "class-variance-authority"
import { clsx } from "clsx"
import { twMerge } from "tailwind-merge"

const cn = (...values) => twMerge(clsx(values))

const buttonVariants = cva(
  "inline-flex shrink-0 cursor-pointer items-center justify-center gap-2 rounded-md text-sm font-medium transition-[background-color,color,border-color,box-shadow,scale] duration-150 active:scale-[.98] focus-visible:outline-2 focus-visible:outline-offset-2 disabled:pointer-events-none disabled:opacity-50 [&_svg]:size-4",
  {
    variants: {
      variant: {
        default: "bg-primary text-primary-foreground hover:bg-primary/90",
        destructive: "bg-destructive text-white hover:bg-destructive/90",
        outline: "border border-border bg-card hover:bg-accent",
        ghost: "hover:bg-accent",
      },
      size: { default: "h-9 px-3.5", sm: "h-8 px-2.5", icon: "size-9" },
    },
    defaultVariants: { variant: "default", size: "default" },
  },
)

export function Button({ className, variant, size, asChild, ...props }) {
  const Component = asChild ? Slot : "button"
  return <Component data-slot="button" className={cn(buttonVariants({ variant, size }), className)} {...props} />
}

export function Input({ className, ...props }) {
  return <input data-slot="input" className={cn("flex h-9 w-full min-w-0 rounded-md border border-border bg-card px-3 text-sm outline-none placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-2 focus-visible:ring-ring/25", className)} {...props} />
}

export function Switch({ className, ...props }) {
  return (
    <SwitchPrimitive.Root data-slot="switch" className={cn("inline-flex h-5 w-9 shrink-0 cursor-pointer items-center rounded-full bg-switch-off p-0.5 transition-colors data-[state=checked]:bg-primary focus-visible:outline-2 focus-visible:outline-offset-2 disabled:cursor-not-allowed disabled:opacity-55", className)} {...props}>
      <SwitchPrimitive.Thumb data-slot="switch-thumb" className="pointer-events-none block size-4 rounded-full bg-white shadow-sm transition-transform data-[state=checked]:translate-x-4" />
    </SwitchPrimitive.Root>
  )
}

export const Tabs = TabsPrimitive.Root
export const TabsContent = TabsPrimitive.Content
export function TabsList({ className, ...props }) {
  return <TabsPrimitive.List data-slot="tabs-list" className={cn("inline-flex min-w-0 items-center gap-0.5 rounded-lg bg-muted p-1", className)} {...props} />
}
export function TabsTrigger({ className, ...props }) {
  return <TabsPrimitive.Trigger data-slot="tabs-trigger" className={cn("cursor-pointer rounded-md px-2.5 py-1.5 text-xs font-semibold transition-colors whitespace-nowrap text-muted-foreground focus-visible:outline-2 focus-visible:outline-offset-2 data-[state=active]:bg-card data-[state=active]:text-foreground data-[state=active]:shadow-sm", className)} {...props} />
}

export function Alert({ className, ...props }) {
  return <div data-slot="alert" role="status" className={cn("rounded-xl border border-border bg-muted px-4 py-3 text-sm", className)} {...props} />
}

export function Label(props) {
  return <label data-slot="label" className="text-sm font-medium" {...props} />
}
